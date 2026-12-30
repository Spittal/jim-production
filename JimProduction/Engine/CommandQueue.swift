import Foundation

/// What the command queue needs from the links.
protocol CommandCarrier: AnyObject {
    /// The unit's own link can take a command now.
    func isResting(_ mac: String) -> Bool
    /// The unit has a link, ready or not: it takes frames from nowhere else (finding 149).
    func isLinked(_ mac: String) -> Bool
    /// Entry units that can pass a command on now, the best first.
    func relays() -> [String]
    /// Every link that can take a command now.
    func allResting() -> [String]
    /// Something needs this unit's own link until `t`.
    func want(_ mac: String, until t: Double)
    /// Runs the steps on this unit's link, its audio paused.
    func carry(_ steps: [UnitLink.Step], on mac: String)
    /// The unit is on the network but still being read: something urgent can go ahead of that.
    func isReading(_ mac: String) -> Bool
    /// When the unit was last heard, by any route.
    func lastHeard(_ mac: String) -> Double?
    func isRolling(_ mac: String) -> Bool
    func name(_ mac: String) -> String
    func note(_ mac: String, _ level: LogEntry.Level, _ text: String)
}

/// Every command in progress. For each unit a command names: send it, wait for the unit to show it,
/// and if it doesn't, send it again another way (a different entry unit, then the unit's own link)
/// until it does or the time is up. Each unit's part always ends in one `CommandResult`.
final class CommandQueue {
    /// How long a unit's own link is waited for, when a command can't be relayed.
    static let linkWait = 30.0
    /// A failed command makes links for its last units only when there are this few of them.
    static let escalateBelow = 4
    /// Off, if not heard for this long after being told to switch off (it takes about 1.5 s, finding 68).
    static let goneAfter = 4.0

    /// One unit's part of a command.
    private struct Leg {
        var target: Target
        var askedAt: Double
        var tries = 0
        /// When its latest try was handed to a link, and when that try's last frame went out.
        var queuedAt: Double?
        var writtenAt: Double?
        var firstWrittenAt: Double?
        /// Entry units it has been tried through.
        var via: [String] = []
        var acked = false
        /// It has read back since, and showed it hasn't done it.
        var contradicted = false
        var answered: Set<Command.Read> = []
        /// Why it hasn't gone out yet.
        var waiting = "no link to send on"
    }

    private final class Flight {
        let command: Command
        var legs: [String: Leg]
        init(_ c: Command, at t: Double) {
            command = c
            legs = Dictionary(c.targets.map { ($0.mac, Leg(target: $0, askedAt: t)) }) { a, _ in a }
        }
    }

    private var flights: [Flight] = []
    private unowned let carrier: CommandCarrier
    private let now: () -> Double
    private let wall: () -> Date
    private let tell: (Command, String, CommandResult) -> Void

    init(carrier: CommandCarrier, now: @escaping () -> Double, wall: @escaping () -> Date, tell: @escaping (Command, String, CommandResult) -> Void) {
        self.carrier = carrier
        self.now = now
        self.wall = wall
        self.tell = tell
    }

    var isEmpty: Bool { flights.isEmpty }

    func add(_ c: Command, at t: Double) {
        for f in flights where f.command.key == c.key {
            for target in c.targets where f.legs[target.mac] != nil { finish(f, target.mac, .replaced) }
        }
        flights.append(Flight(c, at: t))
    }

    /// The unit answers to another node id now: whatever is still to be sent to it goes to that one.
    func renumber(_ mac: String, to node: Int) {
        for f in flights { f.legs[mac]?.target = Target(mac: mac, node: node) }
    }

    /// Ends everything for units that were removed, or everything (`nil`).
    func drop(_ mac: String?, because why: String) {
        for f in flights {
            for m in f.legs.keys where mac == nil || m == mac { finish(f, m, f.legs[m]?.firstWrittenAt == nil ? .notSent(why) : .unconfirmed(acked: false)) }
        }
        flights.removeAll { $0.legs.isEmpty }
    }

    private func finish(_ f: Flight, _ mac: String, _ result: CommandResult) {
        guard f.legs.removeValue(forKey: mac) != nil else { return }
        tell(f.command, mac, result)
    }

    // MARK: Every tick

    func tick(at t: Double, net: NetworkID) {
        for (i, f) in flights.enumerated() {
            // Its time starts when its turn does.
            for mac in f.legs.keys where f.legs[mac]?.queuedAt == nil && isBehind(i, mac) { f.legs[mac]?.askedAt = t }
            giveUp(f, at: t)
            let due = f.legs.values.filter { isDue($0, f.command, at: t) && !isBehind(i, $0.target.mac) }
                .sorted { $0.target.node < $1.target.node }
            if !due.isEmpty { send(f, due, net: net, at: t) }
        }
        flights.removeAll { $0.legs.isEmpty }
    }

    /// An earlier command to the same block of the same unit isn't finished: an acknowledgement
    /// names only the block, so they go one at a time.
    private func isBehind(_ i: Int, _ mac: String) -> Bool {
        let c = flights[i].command
        guard !c.urgent, c.block != nil || c.ownLink else { return false }
        return flights[..<i].contains { $0.legs[mac] != nil && $0.command.block == c.block }
    }

    private func isDue(_ leg: Leg, _ c: Command, at t: Double) -> Bool {
        guard let queued = leg.queuedAt else { return true }
        // It has a link since it was last tried through another unit, which can't reach it any more
        // (finding 149): send on that now.
        let mac = leg.target.mac
        if c.through == nil, !leg.acked, leg.via.last != mac, carrier.isResting(mac) || (c.urgent && carrier.isReading(mac)) { return true }
        return leg.tries < c.tries && t - (leg.writtenAt ?? queued) >= c.every
    }

    private func giveUp(_ f: Flight, at t: Double) {
        let c = f.command
        // One unit can't be left out of a sync: the source passes it on to every unit.
        if c.through != nil, c.notWhileRolling, f.legs.values.allSatisfy({ $0.queuedAt == nil }),
           let mac = c.targets.map(\.mac).first(where: carrier.isRolling) {
            for m in f.legs.keys { finish(f, m, .notSent("\(carrier.name(mac)) is recording")) }
            return
        }
        for leg in f.legs.values {
            let mac = leg.target.mac
            if c.notWhileRolling, carrier.isRolling(mac) {
                finish(f, mac, leg.firstWrittenAt == nil ? .notSent("it is recording") : .unconfirmed(acked: leg.acked))
                continue
            }
            guard let first = leg.firstWrittenAt else {
                let limit = c.ownLink ? Self.linkWait : c.giveUpAfter
                if t - leg.askedAt >= limit { finish(f, mac, .notSent(leg.waiting)) }
                continue
            }
            if case .acknowledgedOrGone = c.proof, t - (carrier.lastHeard(mac) ?? -.infinity) > Self.goneAfter, t - first > Self.goneAfter {
                finish(f, mac, .confirmed)
                continue
            }
            let spent = leg.tries >= c.tries && t - (leg.writtenAt ?? t) >= c.every
            if spent || t - (c.ownLink ? first : leg.askedAt) >= c.giveUpAfter { finish(f, mac, .unconfirmed(acked: leg.acked)) }
        }
    }

    // MARK: Sending

    private func send(_ f: Flight, _ due: [Leg], net: NetworkID, at t: Double) {
        let c = f.command
        // Who carries what: a link's own unit, and one entry unit for all of those without a link.
        var routes: [String: [Leg]] = [:]
        for leg in due {
            let mac = leg.target.mac
            if let source = c.through {
                if carrier.isResting(source) { routes[source, default: []].append(leg) }
            } else if carrier.isLinked(mac) {
                if carrier.isResting(mac) || (c.urgent && carrier.isReading(mac)) { routes[mac, default: []].append(leg) } else { hold(f, mac, "its link was busy") }
            } else if c.ownLink {
                carrier.want(mac, until: t + 2)
                hold(f, mac, "couldn't link to it in \(Int(Self.linkWait)) s")
            } else {
                let relays = carrier.relays()
                // One that hasn't been tried, else the one tried longest ago.
                if let r = relays.first(where: { !leg.via.contains($0) }) ?? relays.min(by: { last(leg, $0) < last(leg, $1) }) {
                    routes[r, default: []].append(leg)
                }
                // The next try may need the unit's own link: start on it.
                if leg.tries > 0, f.legs.count < Self.escalateBelow { carrier.want(mac, until: t + c.every * 2) }
            }
        }
        // Record All's first send goes through every link at once, naming them all: the units start
        // within about a second of each other (findings 15, 43).
        let together = c.urgent && c.targets.count > 1 && due.allSatisfy { $0.queuedAt == nil }
        if together {
            let nodes = due.map(\.target.node)
            for mac in carrier.allResting() where routes[mac] == nil {
                carrier.carry(frames(c, nodes), on: mac)
            }
        }
        for (mac, legs) in routes.sorted(by: { $0.key < $1.key }) {
            let nodes = legs.map(\.target.node)
            // Said it got it and hasn't shown otherwise: only the reading is missing.
            let writing = legs.filter { !$0.acked || $0.contradicted }.map(\.target.node)
            var steps: [UnitLink.Step] = writing.isEmpty ? [] : frames(c, together ? due.map(\.target.node) : writing)
            let macs = legs.map(\.target.mac)
            steps.append(.mark { [weak self, weak f] in if let self, let f { self.written(f, macs) } })
            // Only what is still missing, for a refresh.
            let missing = legs.count == 1 ? c.reads.filter { !legs[0].answered.contains($0) } : c.reads
            for r in missing {
                let p = r.packet(net: net, nodes: nodes)
                if case .everyRead = c.proof { steps.append(.write(p, gap: 0.3)) } else { steps += [.write(p, gap: 0.4), .write(p, gap: 0.4)] }
            }
            for leg in legs {
                let m = leg.target.mac
                f.legs[m]?.queuedAt = t
                f.legs[m]?.writtenAt = nil
                f.legs[m]?.contradicted = false
                f.legs[m]?.via.append(mac)
                note(c, leg, through: mac)
            }
            carrier.carry(steps, on: mac)
        }
    }

    private func last(_ leg: Leg, _ relay: String) -> Int { leg.via.lastIndex(of: relay) ?? -1 }

    private func hold(_ f: Flight, _ mac: String, _ why: String) { f.legs[mac]?.waiting = why }

    /// A frame twice: single writes get lost on hardware. The time is taken afresh for each.
    private func frames(_ c: Command, _ nodes: [Int]) -> [UnitLink.Step] {
        c.frames.flatMap { f in
            let make = { [wall] in f.make(nodes, wall()) }
            return [UnitLink.Step.writeNow(make, gap: 0.3), .writeNow(make, gap: f.then)]
        }
    }

    private func note(_ c: Command, _ leg: Leg, through link: String) {
        let mac = leg.target.mac
        let way = link == mac ? "on its own link" : "through \(carrier.name(link))"
        if leg.tries > 0 {
            carrier.note(mac, .command, "\(c.name): not confirmed yet. Try \(leg.tries + 1) of \(c.tries), \(way)")
        } else if leg.queuedAt == nil {
            carrier.note(mac, .info, "\(c.name): sending \(way)")
        }
    }

    private func written(_ f: Flight, _ macs: [String]) {
        for m in macs {
            f.legs[m]?.tries += 1
            f.legs[m]?.writtenAt = now()
            if f.legs[m]?.firstWrittenAt == nil { f.legs[m]?.firstWrittenAt = now() }
        }
    }

    // MARK: What came back

    /// `from`: the unit it is about. Called after the listener has been given it.
    func heard(_ incoming: Incoming, from mac: String, at t: Double, date: Date) {
        if case .reply(let r) = incoming, r.isWriteAck {
            // The latest command to that block is the one it answers.
            guard let f = flights.last(where: { $0.command.block?.rawValue == r.kind && $0.legs[mac]?.firstWrittenAt != nil && $0.command.answers(r) }) else { return }
            guard r.error == 0 else { finish(f, mac, .refused(r.error)); return }
            f.legs[mac]?.acked = true
            switch f.command.proof {
            case .acknowledged, .acknowledgedOrGone: finish(f, mac, .confirmed)
            case .reading, .everyRead: break
            }
            return
        }
        for f in flights {
            guard let leg = f.legs[mac], leg.firstWrittenAt != nil else { continue }
            switch f.command.proof {
            case .reading(let shows):
                switch shows(incoming, date) {
                case true?: finish(f, mac, .confirmed)
                // A reading from before it landed can still be on its way.
                case false?: if let w = leg.writtenAt, t - w > 1 { f.legs[mac]?.contradicted = true }
                case nil: break
                }
            case .everyRead:
                guard let read = incoming.read else { continue }
                f.legs[mac]?.answered.insert(read)
                if let got = f.legs[mac]?.answered, got.isSuperset(of: f.command.reads) { finish(f, mac, .confirmed) }
            case .acknowledged, .acknowledgedOrGone: break
            }
        }
    }
}

extension Incoming {
    /// The read this answers.
    var read: Command.Read? {
        switch self {
        case .reply(let r): r.isWriteAck ? nil : Vega.Header(rawValue: r.kind).map { .block($0) }
        case .track: .track
        default: nil
        }
    }
}
