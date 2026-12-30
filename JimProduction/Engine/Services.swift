import Foundation

/// What can be asked of a Deity unit, whichever kind. Every call becomes one `Command`: sent, read
/// back, sent again another way if need be, and answered with exactly one result per unit.
protocol DeityService {
    var network: NetworkID { get }
    var send: (Command) -> Void { get }
    /// The live block the unit's timecode is read from.
    static var status: Vega.Header { get }
}

typealias CommandDone = (_ mac: String, CommandResult) -> Void

extension DeityService {
    /// Changes one setting. Confirmed by reading it back: units acknowledge values they then ignore (finding 70).
    func change(_ setting: UnitSetting, on unit: Target, done: @escaping CommandDone) {
        let net = network, key = setting.key, want = setting.expected
        send(Command(name: "Set \(key.label.lowercased())", key: "set \(key.rawValue)", targets: [unit],
                     frames: [.init(make: { nodes, _ in setting.packet(net: net, node: nodes[0]) })],
                     block: key.readBack,
                     reads: [key.readBack.map { .block($0) } ?? .track],
                     proof: .reading { incoming, _ in UnitReadings(incoming).text(key).map { $0 == want } },
                     ownLink: key.readBack == nil,
                     notWhileRolling: !key.allowedWhileRecording, done: done))
    }

    /// Sets this unit's timecode, and no other's: worked out as each frame goes out, at the unit's own rate.
    func setTimecode(_ target: TimecodeTarget, rate: FrameRate, on unit: Target, done: @escaping CommandDone) {
        let net = network
        send(Command(name: "Set timecode", key: "timecode", targets: [unit],
                     // The frame lands about 80 ms after it is sent (finding 5).
                     frames: [.init(make: { nodes, now in
                         .live(Vega.setTimecode(target.timecode(at: now.addingTimeInterval(0.08), rate: rate), net: net, nodes: nodes))
                     })],
                     block: .tcLive,
                     reads: [.block(Self.status)],
                     proof: .reading { incoming, now in
                         UnitReadings(incoming).timecode.map {
                             // Readings through the mesh arrive late, never early.
                             (-1.5...0.5).contains(rate.shortest($0.seconds(rate) - target.timecode(at: now, rate: rate).seconds(rate)))
                         }
                     },
                     notWhileRolling: true, done: done))
    }

    /// Switches a unit off (finding 68). It has to be switched on again by hand. It is off once it says
    /// so or goes quiet.
    func turnOff(_ unit: Target, done: @escaping CommandDone) {
        let net = network
        send(Command(name: "Turn off", key: "power", targets: [unit],
                     frames: [.init(make: { nodes, _ in .live(Vega.powerOff(net: net, nodes: nodes)) })],
                     block: .general, answers: { $0.data[10] & 0x80 != 0 },
                     proof: .acknowledgedOrGone,
                     notWhileRolling: true, done: done))
    }
}

/// A PR-2 recorder.
struct PR2Service: DeityService {
    let network: NetworkID
    let send: (Command) -> Void
    static let status = Vega.Header.recLive1
    /// Every block the app uses, read as its link comes up. The last is only read on its own link.
    static let everything: [Command.Read] = [.block(.recLive1), .block(.recLive2), .block(.general2), .block(.general),
                                             .block(.tcLive), .block(.file3), .track]

    /// Starts or stops these recorders. Confirmed by each one's own status. The operator is told
    /// within 8 s if one hasn't shown it.
    func record(_ on: Bool, on units: [Target], done: @escaping CommandDone) {
        let net = network
        send(Command(name: on ? "Start recording" : "Stop recording", key: "record", targets: units,
                     frames: [.init(make: { nodes, _ in .live(Vega.record(on, net: net, nodes: nodes)) })],
                     block: .recLive1, answers: { $0.data[10] >> 6 == (on ? 1 : 0) },
                     reads: [.block(.recLive1)],
                     proof: .reading { incoming, _ in UnitReadings(incoming).state.map { ($0 == .recording) == on } },
                     urgent: true, tries: 4, every: 2, giveUpAfter: 8, done: done))
    }

    /// Sets the date and time to the Mac's (finding 50). Not during a take.
    func setClock(on units: [Target], done: @escaping CommandDone) {
        let net = network
        send(Command(name: "Set date and time", key: "clock", targets: units,
                     frames: [.init(make: { nodes, now in .live(Vega.setClock(DeviceClock(now), net: net, nodes: nodes)) })],
                     block: .general, answers: { $0.data[10] & 0x80 == 0 },
                     reads: [.block(.general)],
                     // Whole seconds, and a relayed reading can be a second or two old.
                     proof: .reading { incoming, now in UnitReadings(incoming).clock?.date().map { abs($0.timeIntervalSince(now)) <= 5 } },
                     notWhileRolling: true, done: done))
    }

    /// Reads everything again. `track` (low cut, limiter) needs the unit's own link, so it is for one
    /// unit at a time.
    func refresh(_ units: [Target], track: Bool, done: @escaping CommandDone) {
        send(Command(name: "Read settings", key: "refresh", targets: units,
                     reads: track ? Self.everything : Self.everything.filter { $0 != .track },
                     proof: .everyRead, ownLink: track, every: 4, giveUpAfter: 14, done: done))
    }
}

/// A TC-1 timecode box.
struct TC1Service: DeityService {
    let network: NetworkID
    let send: (Command) -> Void
    static let status = Vega.Header.tcLive

    /// Seconds from sending a sync until every unit has taken it: the frames take under 3, and units
    /// adopt the timecode within 3 more (finding 34).
    static let syncTakes = 6.0

    /// Every unit named takes the timecode of `source`, as when SYNC is pressed on it. `source` may be a
    /// recorder too. It must be the only unit linked (`Transport.setSolo`): the others take frames only
    /// from their own link if they have one. `units` leaves out the source, which acknowledges only
    /// the first phase; the rest acknowledge the second 3 to 8 s after it (sync-atem.trace).
    ///
    /// One try only: sent again, it has to be to every unit, once the source is alone again.
    func sync(to source: Target, units: [Target], userBits: [UInt8], done: @escaping CommandDone) {
        let net = network, all = ([source] + units).map(\.node)
        func phase(real: Bool, then: Double) -> Command.Frame {
            .init(make: { _, _ in .live(Vega.syncAll(real: real, userBits: userBits, net: net, nodes: all)) }, then: then)
        }
        send(Command(name: "Sync All", key: "sync", targets: units,
                     frames: [phase(real: false, then: 1.5), phase(real: true, then: 0.5)],
                     block: .tcLive, answers: { $0.data[1] == 0x30 },
                     proof: .acknowledged, through: source.mac, notWhileRolling: true,
                     tries: 1, every: 10, giveUpAfter: 12, done: done))
    }
}
