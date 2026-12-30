import Foundation

/// What the lights' links ask of Bluetooth. `Radio` is the real one; the tests have a fake whose
/// lights lose power and go deaf. A light's id is CoreBluetooth's identifier for it, as text.
protocol LightWire: AnyObject {
    var isOn: Bool { get }
    /// Of these, the lights the Mac has met before and can connect to without hearing an advert.
    func knownLights(_ ids: [String]) -> [String]
    /// Answered with `connected` or `connectFailed`. It never times out: it completes when the light
    /// is on and in range.
    func connectLight(_ id: String)
    /// Closes the link, or gives up a connect still waiting. A held link answers with `disconnected`.
    func disconnectLight(_ id: String)
    /// Finds the Neewer service and its command and reply characteristics. Answered with `discovered`.
    func discoverLight(_ id: String)
    /// Whether a frame written now goes out rather than being dropped.
    func lightReady(_ id: String) -> Bool
    func writeLight(_ frame: [UInt8], to id: String)
    /// Asks the link's signal strength. Answered with `signal`; a dead link never answers.
    func readLightSignal(_ id: String)
}

/// Neewer panels: one held link per added light, as every well-used Neewer project does (a light
/// takes commands only over its own connection, and connecting takes seconds). No CoreBluetooth in
/// it: `Radio` is its `LightWire` and passes on what happens to a light's connection.
///
/// - Lights are known by CoreBluetooth's identifier (their adverts carry no MAC), connected from the
///   advert or straight from the identifier the system remembers.
/// - Commands go through a `LightSender` per light: paced, latest-value-wins, final value twice.
/// - Links can go half-dead with no disconnect (NeewerLite's finding): the signal strength is read
///   every 20 s, and three unanswered reads in a row drop and remake the link.
/// - A lost link is remade for as long as the light is added.
/// - On connect it sends only the power check. The fleet then sends the light's saved setting
///   (`Fleet.lightLinkChanged`), because a light that lost power comes back at its own.
/// - `close` lets every link go before the app quits.
final class LightLinks {
    static let rssiEvery = 20.0
    static let rssiTimeout = 12.0
    static let rssiMissesAllowed = 3
    /// Seconds before a failed connect is tried again.
    static let retryAfter = 2.0

    /// What discovery found on a light.
    enum Found: Equatable {
        case ready
        case noService(found: [String])
        case noCommand
    }

    private final class Link {
        let id: String
        let record: DeviceRecord
        var phase = LinkPhase.connecting(attempt: 1)
        var attempt = 1
        /// nil until the light is ready for commands, and whenever its link is down.
        var sender: LightSender?
        var lastRSSIAt = 0.0
        var rssiAskedAt: Double?
        var rssiMisses = 0
        /// A connect failed: when to try again.
        var retryAt: Double?

        init(_ id: String, _ r: DeviceRecord) {
            self.id = id
            record = r
        }
    }

    private unowned let wire: LightWire
    private let now: () -> Double
    private let toFleet: (@escaping (Fleet) -> Void) -> Void
    private var wanted: [String: DeviceRecord] = [:]
    private var links: [String: Link] = [:]
    private var closing = false

    init(wire: LightWire, now: @escaping () -> Double, toFleet: @escaping (@escaping (Fleet) -> Void) -> Void) {
        self.wire = wire
        self.now = now
        self.toFleet = toFleet
    }

    func owns(_ id: String) -> Bool { links[id] != nil }

    /// Connections held or being made, for the radio's link budget.
    var linkCount: Int { links.count }

    private func phase(_ link: Link, _ p: LinkPhase, _ note: String? = nil) {
        link.phase = p
        let id = link.id
        toFleet { $0.linkChanged(id, p, note: note) }
    }

    private func note(_ link: Link, _ text: String) {
        let id = link.id
        toFleet { $0.light(id)?.log.info(text) }
    }

    // MARK: From the radio

    /// The added lights. Drops links to removed ones and connects to the rest.
    func update(_ devices: [DeviceRecord]) {
        guard !closing else { return }
        wanted = [:]
        for d in devices where d.kind == .light { wanted[d.mac] = d }
        for (id, _) in links where wanted[id] == nil {
            wire.disconnectLight(id)
            links[id] = nil
        }
        connectKnown()
    }

    /// Connects to added lights the system already knows, without waiting for an advert.
    func connectKnown() {
        guard wire.isOn, !closing else { return }
        let missing = wanted.keys.filter { links[$0] == nil }
        for id in wire.knownLights(missing) { connect(id) }
    }

    /// An added light has no working link: the radio keeps looking for it.
    var anyMissing: Bool { wanted.keys.contains { !(links[$0]?.phase.isLinked ?? false) } }

    func advertised(_ id: String) {
        if !closing, wanted[id] != nil, links[id] == nil { connect(id) }
    }

    func bluetoothDown(_ text: String) {
        for link in links.values { phase(link, .notSeen, text) }
        links = [:]
    }

    private func connect(_ id: String) {
        guard let record = wanted[id] else { return }
        let link = Link(id, record)
        links[id] = link
        wire.connectLight(id)
        phase(link, .connecting(attempt: 1), "Connecting")
    }

    /// Sets the light's output, paced by its sender. Ignored with a note if it isn't ready.
    func set(_ id: String, to state: LightState) {
        guard !closing, let link = links[id], link.sender != nil else {
            toFleet { $0.light(id)?.log.warning("Not sent: the light isn't linked") }
            return
        }
        link.sender?.set(state)
    }

    /// Before the app quits: stops sending and lets every link go, and gives up the connects still
    /// waiting. Some Neewer lights are reported to refuse new connections until power-cycled when a
    /// link dies without being closed (bleewerlite-esphome's notes; not seen on ours).
    func close() {
        guard !closing else { return }
        closing = true
        for link in Array(links.values) {
            if link.phase.isLinked {
                note(link, "Closing the link: the app is quitting")
            } else {
                links[link.id] = nil
            }
            wire.disconnectLight(link.id)
        }
    }

    // MARK: Schedule

    func tick() {
        guard !closing else { return }
        let t = now()
        for link in Array(links.values) {
            if let at = link.retryAt {
                guard t >= at else { continue }
                link.retryAt = nil
                wire.connectLight(link.id)
            } else if link.phase.isLinked {
                send(link, at: t)
                watch(link, at: t)
            }
        }
    }

    private func send(_ link: Link, at t: Double) {
        guard link.sender != nil else { return }
        let step = link.sender!.step(at: t, ready: wire.lightReady(link.id))
        if let frame = step.frame { wire.writeLight(frame, to: link.id) }
        let id = link.id
        if let settled = step.settled { toFleet { $0.lightDelivered(id, settled) } }
        if step.powerSilent { note(link, "Doesn't answer the power check, so power can't be confirmed. Commands still go out.") }
    }

    private func watch(_ link: Link, at t: Double) {
        if let asked = link.rssiAskedAt {
            guard t - asked > Self.rssiTimeout else { return }
            link.rssiAskedAt = nil
            link.rssiMisses += 1
            if link.rssiMisses >= Self.rssiMissesAllowed {
                link.rssiMisses = 0
                link.sender = nil
                phase(link, .failed("Link stopped answering"), "No answer to \(Self.rssiMissesAllowed) signal checks in a row; dropping the link and reconnecting")
                wire.disconnectLight(link.id)
            }
        } else if t - link.lastRSSIAt >= Self.rssiEvery {
            link.lastRSSIAt = t
            link.rssiAskedAt = t
            wire.readLightSignal(link.id)
        }
    }

    // MARK: What happened to a light's connection

    func connected(_ id: String) {
        guard let link = links[id] else { return }
        link.sender = nil
        link.rssiAskedAt = nil
        link.rssiMisses = 0
        link.lastRSSIAt = now()
        phase(link, .discovering, link.attempt > 1 ? "Reconnected" : "Linked")
        wire.discoverLight(id)
    }

    func disconnected(_ id: String, why: String?) {
        guard let link = links[id] else { return }
        link.sender = nil
        if closing {
            note(link, "Link closed")
            links[id] = nil
            return
        }
        link.attempt += 1
        phase(link, .connecting(attempt: link.attempt), "Link lost\(why.map { ": \($0)" } ?? ""). Reconnecting")
        wire.connectLight(id)
    }

    func connectFailed(_ id: String, why: String?) {
        guard let link = links[id], !closing else { return }
        link.attempt += 1
        link.retryAt = now() + Self.retryAfter
        phase(link, .connecting(attempt: link.attempt), "Connect failed: \(why ?? "unknown"). Retrying")
    }

    func discovered(_ id: String, _ found: Found) {
        guard let link = links[id], !closing else { return }
        switch found {
        case .noService(let services):
            phase(link, .failed("Not a Neewer light we know"), "No Neewer service (found \(services.joined(separator: ", ")))")
        case .noCommand:
            phase(link, .failed("No command characteristic"), "The Neewer service has no command characteristic")
        case .ready:
            guard let model = link.record.model else {
                phase(link, .polling, "Linked, but the model isn't known, so nothing will be sent")
                return
            }
            var sender = LightSender(model: model)
            sender.askPower()
            link.sender = sender
            phase(link, .polling, "Ready. Neewer control is untested on our lights: commands are paced at \(Int(1 / LightSender.interval)) a second")
        }
    }

    func received(_ id: String, _ bytes: [UInt8]) {
        guard let link = links[id] else { return }
        switch Neewer.parse(bytes) {
        case .power(let on):
            link.sender?.heardPower()
            let t = now()
            toFleet { $0.lightReported(id, on: on, at: t) }
        case .channel(let ch):
            note(link, "Reports channel \(ch)")
        case nil:
            note(link, "Sent something we don't know: \(bytes.hex)")
        }
    }

    /// The answer to a signal check. `rssi` is nil when the read failed, which still shows the link
    /// is there.
    func signal(_ id: String, rssi: Int?) {
        guard let link = links[id] else { return }
        link.rssiAskedAt = nil
        guard let rssi else { return }
        link.rssiMisses = 0
        toFleet { $0.lightSignal(id, rssi: rssi) }
    }
}
