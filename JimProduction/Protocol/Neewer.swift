import Foundation

/// The legacy Neewer `0x78` protocol, enough for power and white light (docs/protocol/05-neewer.md).
/// Every value here is read from open-source projects' code and captures; none has been seen
/// working on our own lights yet.
///
/// Frame: `78 tag len payload[len] sum`, sum = all preceding bytes mod 256.
enum Neewer {
    static let service = "69400001-B5A3-F393-E0A9-E50E24DCCA99"
    static let writeCharacteristic = "69400002-B5A3-F393-E0A9-E50E24DCCA99"
    static let notifyCharacteristic = "69400003-B5A3-F393-E0A9-E50E24DCCA99"

    static func frame(_ tag: UInt8, _ payload: [UInt8]) -> [UInt8] {
        let body = [0x78, tag, UInt8(payload.count)] + payload
        return body + [body.checksum]
    }

    /// On, or standby: `78 81 01 01 FB` / `78 81 01 02 FC`.
    static func power(_ on: Bool) -> [UInt8] { frame(0x81, [on ? 0x01 : 0x02]) }

    /// White light. The 660 PRO takes the 2-byte form (`78 87 02 brr cct`), the CB120B only the
    /// 5-byte form with green-magenta tint offset by 50 (`78 87 05 brr cct gm+50 00 00`, `32` =
    /// neutral). Each form has a hardware capture on that model, in other people's projects.
    static func white(brightness: Int, kelvin: Int, gm: Int = 0, model: LightModel) -> [UInt8] {
        let b = UInt8(min(max(brightness, 0), 100))
        let k = UInt8(min(max(kelvin, model.kelvin.lowerBound), model.kelvin.upperBound) / 100)
        switch model {
        case .rgb660Pro: return frame(0x87, [b, k])
        case .cb120b: return frame(0x87, [b, k, UInt8(min(max(gm, -50), 50) + 50), 0x00, 0x00])
        }
    }

    /// Colour: `78 86 04 hueLo hueHi sat brr`, hue 0-360 little-endian (read from NeewerLite-Python).
    static func hsi(hue: Int, saturation: Int, brightness: Int) -> [UInt8] {
        let h = min(max(hue, 0), 360)
        return frame(0x86, [UInt8(h & 0xFF), UInt8(h >> 8), UInt8(min(max(saturation, 0), 100)), UInt8(min(max(brightness, 0), 100))])
    }

    /// A built-in animation: `78 88 02 brr fx`, fx 1-9 (read from source; names unconfirmed).
    static func effect(_ e: LightEffect, brightness: Int) -> [UInt8] {
        frame(0x88, [UInt8(min(max(brightness, 0), 100)), UInt8(e.rawValue)])
    }

    /// The frame that sets `s`'s brightness and colour (not its power). `s` should already be fitted
    /// to the model (`LightModel.fit`).
    static func output(_ s: LightState, model: LightModel) -> [UInt8] {
        switch s.colour {
        case .white(let k, let gm): white(brightness: s.brightness, kelvin: k, gm: gm, model: model)
        case .colour(let h, let sat): hsi(hue: h, saturation: sat, brightness: s.brightness)
        case .effect(let e): effect(e, brightness: s.brightness)
        }
    }

    /// Answered `78 02 01 <01 on / 02 standby> sum`. Not known whether the CB120B answers.
    static let powerQuery = frame(0x85, [])

    /// What a light sends back to the power query.
    static func powerReply(on: Bool) -> [UInt8] { frame(0x02, [on ? 0x01 : 0x02]) }

    enum Reply: Equatable {
        case power(on: Bool)
        case channel(Int)
    }

    /// A notification from the light, or nil if it isn't a well-formed reply we know.
    static func parse(_ b: [UInt8]) -> Reply? {
        guard let (tag, p) = unframe(b), let first = p.first else { return nil }
        switch (tag, first) {
        case (0x02, 0x01): return .power(on: true)
        case (0x02, 0x02): return .power(on: false)
        case (0x01, let ch): return .channel(Int(ch))
        default: return nil
        }
    }

    /// A command as a light reads it. Used by the mock panels to check what the app sends.
    enum Command: Equatable {
        case power(on: Bool)
        /// `gm` is nil in the 2-byte form.
        case white(brightness: Int, kelvin: Int, gm: Int?)
        case hsi(hue: Int, saturation: Int, brightness: Int)
        case effect(Int, brightness: Int)
        case powerQuery
    }

    static func command(_ b: [UInt8]) -> Command? {
        guard let (tag, p) = unframe(b) else { return nil }
        switch (tag, p.count) {
        case (0x81, 1) where p[0] == 1 || p[0] == 2: return .power(on: p[0] == 1)
        case (0x87, 2): return .white(brightness: Int(p[0]), kelvin: Int(p[1]) * 100, gm: nil)
        case (0x87, 5): return .white(brightness: Int(p[0]), kelvin: Int(p[1]) * 100, gm: Int(p[2]) - 50)
        case (0x86, 4): return .hsi(hue: Int(p[0]) | Int(p[1]) << 8, saturation: Int(p[2]), brightness: Int(p[3]))
        case (0x88, 2): return .effect(Int(p[1]), brightness: Int(p[0]))
        case (0x85, 0): return .powerQuery
        default: return nil
        }
    }

    /// Tag and payload of a well-formed frame.
    private static func unframe(_ b: [UInt8]) -> (UInt8, [UInt8])? {
        guard b.count >= 4, b[0] == 0x78, Int(b[2]) == b.count - 4, b[..<(b.count - 1)].checksum == b[b.count - 1] else { return nil }
        return (b[1], Array(b[3..<(b.count - 1)]))
    }
}

extension LightModel {
    /// From the advertised name: `NEEWER-RGB660 PRO`, and `NW-20230112&<serial>` for the CB120B.
    /// Other Neewer models may share the `NW-` prefix; only the CB120B uses it on this production.
    init?(advertName name: String) {
        if name.hasPrefix("NEEWER"), name.contains("660") { self = .rgb660Pro }
        else if name.hasPrefix("NW-20230112") { self = .cb120b }
        else { return nil }
    }
}

/// Paces one light's commands. Panels lock up when flooded and need a power cycle, so:
/// - at most one frame per `interval`, and only when Bluetooth says it can take one;
/// - only the latest wanted state is sent (a fade's in-between steps are dropped if they come
///   faster than the pace), and nothing is sent twice in a row except
/// - the final value, which is sent a second time once things are quiet;
/// - then the light is asked whether it is on.
/// Pure value type: the link (real or mock) feeds it the time and writes what it returns.
struct LightSender {
    /// Seconds between frames to one light: 5 a second. Start slow; raise it once tested on hardware.
    static let interval = 0.2
    /// Power checks unanswered before the light is reported as not answering them.
    static let powerAsksAllowed = 3

    /// One turn: what to write, and what to tell the fleet.
    struct Step {
        var frame: [UInt8]?
        /// The final frame for this state just went out a second time.
        var settled: LightState?
        /// Set once, when the light has ignored `powerAsksAllowed` power checks in a row.
        var powerSilent = false
    }

    let model: LightModel
    private(set) var target: LightState?
    private var sentOn: Bool?
    private var sentOutput: [UInt8]?
    private var finalSent = true
    private var lastWriteAt = -Double.infinity
    private var wantsPowerQuery = false
    private var powerAsks = 0
    private var powerAnswered = false

    init(model: LightModel) { self.model = model }

    /// What the light should be, fitted to the model. Ignored if the model can't show it.
    mutating func set(_ s: LightState) {
        guard let s = model.fit(s), s != target else { return }
        target = s
        finalSent = false
    }

    mutating func askPower() { wantsPowerQuery = true }

    /// The light answered a power check.
    mutating func heardPower() { powerAnswered = true }

    /// This turn's frame, if any. `ready` is CoreBluetooth's `canSendWriteWithoutResponse`.
    mutating func step(at t: Double, ready: Bool) -> Step {
        var out = Step()
        guard ready, t - lastWriteAt >= Self.interval, let frame = pick(&out) else { return out }
        lastWriteAt = t
        out.frame = frame
        if frame == Neewer.powerQuery, !powerAnswered {
            powerAsks += 1
            out.powerSilent = powerAsks == Self.powerAsksAllowed
        }
        return out
    }

    private mutating func pick(_ out: inout Step) -> [UInt8]? {
        if let s = target {
            let output = Neewer.output(s, model: model)
            if s.on {
                // Output first, so a light coming on doesn't flash its old setting; then power; then
                // the output again in case standby ignored it.
                if sentOn != true, sentOutput != output { sentOutput = output; return output }
                if sentOn != true { sentOn = true; sentOutput = nil; return Neewer.power(true) }
                if sentOutput != output { sentOutput = output; return output }
            } else if sentOn != false {
                sentOn = false
                return Neewer.power(false)
            }
            if !finalSent {
                finalSent = true
                out.settled = s
                wantsPowerQuery = true
                return s.on ? output : Neewer.power(false)
            }
        }
        if wantsPowerQuery {
            wantsPowerQuery = false
            return Neewer.powerQuery
        }
        return nil
    }
}
