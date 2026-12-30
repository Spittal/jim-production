import Foundation

/// Stand-in Neewer panels for `--fake-lights`, for working without the real lights.
///
/// Each mock gets what `LightLinks` gives a real light, minus CoreBluetooth:
/// - a `LightSender` paces its frames, sends the final value twice and follows with a power check;
/// - the panel reads every frame back with `Neewer.command`, the way a light would, and shows the
///   result (`Light.mockShows`).
///
/// So scenes, fades, pacing and each model's frames are exercised end to end. The panel warns, in
/// the light's log, about:
/// - frames closer together than the pace, which can lock up a real panel;
/// - frames its model doesn't take, for example colour sent to a CB120B;
/// - frames it can't read.
///
/// The 660 PROs answer the power check. The CB120Bs don't, because nobody has seen whether the real
/// ones do.
final class MockLights {
    /// Seconds a simulated link drop lasts before the mock reconnects.
    static let reconnectAfter = 2.0

    private final class Panel {
        let id: String
        let model: LightModel
        /// nil while the link is down.
        var sender: LightSender?
        var shows: LightState
        var lastFrameAt: Double?
        var reconnectAt: Double?

        init(id: String, model: LightModel) {
            self.id = id
            self.model = model
            shows = model.startingState
        }
    }

    private weak var fleet: Fleet?
    private var panels: [String: Panel] = [:]

    init(fleet: Fleet) { self.fleet = fleet }

    func add(_ l: Light) {
        guard let model = l.model else { return }
        let p = Panel(id: l.id, model: model)
        panels[l.id] = p
        l.mockShows = p.shows
        l.log.info("Mock \(model.text), not a real light. Its frames go through the real sender and a stand-in panel reads them back.")
        link(p)
    }

    func remove(_ id: String) { panels[id] = nil }

    func set(_ id: String, to state: LightState) {
        guard let p = panels[id], p.sender != nil else {
            fleet?.light(id)?.log.warning("Not sent: the light isn't linked")
            return
        }
        p.sender?.set(state)
    }

    /// Drops the link the way a real one drops: the app forgets what it set. The panel keeps
    /// showing it, and the mock reconnects after `reconnectAfter` seconds.
    func dropLink(_ id: String) {
        guard let fleet, let p = panels[id], p.sender != nil else { return }
        p.sender = nil
        p.reconnectAt = fleet.now() + Self.reconnectAfter
        fleet.linkChanged(id, .connecting(attempt: 2), note: "Link lost (simulated). Reconnecting")
    }

    /// Every 50 ms, like the radio's tick.
    func tick() {
        guard let fleet else { return }
        let t = fleet.now()
        for p in panels.values {
            if let at = p.reconnectAt {
                if t >= at { link(p) }
                continue
            }
            guard p.sender != nil else { continue }
            let step = p.sender!.step(at: t, ready: true)
            if let frame = step.frame { receive(p, frame, at: t) }
            if let settled = step.settled { fleet.lightDelivered(p.id, settled) }
            if step.powerSilent {
                fleet.light(p.id)?.log.info("Doesn't answer the power check, so power can't be confirmed. Commands still go out.")
            }
        }
    }

    private func link(_ p: Panel) {
        var sender = LightSender(model: p.model)
        sender.askPower()
        p.sender = sender
        p.reconnectAt = nil
        p.lastFrameAt = nil
        fleet?.linkChanged(p.id, .polling, note: "Ready (mock panel)")
    }

    /// The panel's side: read the frame and change what it shows, or answer the power check.
    private func receive(_ p: Panel, _ frame: [UInt8], at t: Double) {
        guard let fleet, let l = fleet.light(p.id) else { return }
        if let last = p.lastFrameAt, t - last < LightSender.interval - 0.001 {
            l.log.warning("Mock panel: frames \(Int(((t - last) * 1000).rounded())) ms apart, faster than the pace. A real panel may lock up")
        }
        p.lastFrameAt = t
        guard let command = Neewer.command(frame) else {
            l.log.warning("Mock panel: couldn't read \(frame.hex)")
            return
        }
        var s = p.shows
        switch command {
        case .power(let on):
            s.on = on
        case .white(let b, let k, let gm):
            // The 660 PRO takes the 2-byte form, the CB120B the 5-byte form with tint.
            guard (gm != nil) == p.model.hasTint else {
                l.log.warning("Mock panel: a \(p.model.text) doesn't take the \(gm == nil ? "2" : "5")-byte white frame; ignored (\(frame.hex))")
                return
            }
            s.brightness = b
            s.colour = .white(kelvin: k, gm: gm ?? 0)
        case .hsi(let h, let sat, let b):
            guard p.model.hasColour else {
                l.log.warning("Mock panel: a \(p.model.text) has no colour mode; ignored (\(frame.hex))")
                return
            }
            s.brightness = b
            s.colour = .colour(hue: h, saturation: sat)
        case .effect(let n, let b):
            guard p.model.hasColour, let e = LightEffect(rawValue: n) else {
                l.log.warning("Mock panel: a \(p.model.text) has no effect \(n); ignored (\(frame.hex))")
                return
            }
            s.brightness = b
            s.colour = .effect(e)
        case .powerQuery:
            guard p.model == .rgb660Pro else { return }
            // Through the same parser as a real light's reply.
            if case .power(let on) = Neewer.parse(Neewer.powerReply(on: s.on)) {
                p.sender?.heardPower()
                fleet.lightReported(p.id, on: on, at: t)
            }
            return
        }
        p.shows = s
        l.mockShows = s
    }
}
