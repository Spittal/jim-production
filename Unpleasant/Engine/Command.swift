import Foundation

/// A unit a command is for.
struct Target: Hashable {
    let mac: String
    let node: Int
}

/// How a command ended, for one unit. Every command ends in exactly one of these for every unit it
/// names: nothing is sent and forgotten.
enum CommandResult: Equatable {
    /// The unit showed it did it (what counts is the command's `proof`).
    case confirmed
    /// The unit answered with an error code.
    case refused(Int)
    /// It never went out, and why.
    case notSent(String)
    /// It went out, as often as allowed, and the unit never showed it did it. `acked`: it did say
    /// it got it (units acknowledge values they then ignore, finding 70).
    case unconfirmed(acked: Bool)
    /// A newer command took its place before this one was confirmed.
    case replaced
}

/// One thing asked of one or more units. The engine picks the route, sends each frame twice (single
/// writes get lost), reads back, and tries again another way until each unit has shown it or the
/// time is up. `PR2Service` and `TC1Service` make these.
struct Command {
    enum Read: Hashable {
        case block(Vega.Header)
        /// Low cut and limiter: only over the unit's own link.
        case track

        func packet(net: NetworkID, nodes: [Int]) -> Vega.Packet {
            switch self {
            case .block(let h): .live(Vega.read(h, net: net, nodes: nodes))
            case .track: .big(Vega.trackRead)
            }
        }
    }

    enum Proof {
        /// The unit's own acknowledgement is enough.
        case acknowledged
        /// Acknowledged, or it went quiet: switching off.
        case acknowledgedOrGone
        /// What the unit reads: true if it shows the change, false if it shows it isn't there, nil if
        /// this isn't about it. The date is when it was read.
        case reading((Incoming, Date) -> Bool?)
        /// Every block in `reads` has arrived.
        case everyRead
    }

    /// One frame, made when it is sent (some carry the time), and the pause after it.
    struct Frame {
        let make: (_ nodes: [Int], _ now: Date) -> Vega.Packet
        var then = 0.5
    }

    /// In words, for the logs: "Start recording".
    let name: String
    /// A new command with the same key takes the place of an unfinished one to the same unit.
    let key: String
    let targets: [Target]
    var frames: [Frame] = []
    /// The block the frames write, which acknowledgements name.
    var block: Vega.Header?
    /// Whether an acknowledgement of that block is this command's: they echo what they acknowledge.
    var answers: (NodeReply) -> Bool = { _ in true }
    var reads: [Read] = []
    let proof: Proof
    /// Can't be relayed: big packets go only over the unit's own link.
    var ownLink = false
    /// Goes out through this unit's link and no other: a sync's source.
    var through: String?
    /// Never sent to a unit last seen recording. Checked before every try, not only the first.
    var notWhileRolling = false
    /// Doesn't wait for other commands to the same block: starting and stopping.
    var urgent = false
    var tries = 3
    /// Seconds from a try to the next.
    var every = 3.0
    /// Seconds from being asked to giving up; from first being sent, if it had to wait for a link.
    var giveUpAfter = 10.0
    /// Told once for every target, on the main thread, after the reading that proved it.
    var done: (_ mac: String, CommandResult) -> Void
}
