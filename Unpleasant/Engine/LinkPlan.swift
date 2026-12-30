import Foundation

/// Which units hold a link. The mesh is the layout (owner, 18 Dec 2026): `entries` recorders keep one
/// and everything else is read through them. Another unit gets a link only while something needs it:
/// audio, a command, a sync, or when the mesh stops bringing its status.
struct LinkPlan {
    static let entries = 4
    /// Links the Mac holds well: 15 ran clean, 17 stalled every link for 15 s at a time (finding 135).
    /// Lights and a join in progress count too.
    static let maxLinks = 15
    /// How long a link is kept after its unit's audio is turned off. MIC 3 was let go 1.4 s after its
    /// stream ended and never answered again until power cycled; MIC 6 had its link dropped 0.3 s after
    /// audio-off and stuck (findings 162, 169). Inferred from those two: give the unit time to settle.
    static let afterStream = 10.0
    /// Nothing is asked for this long before links are let go, for the same reason.
    static let quietBefore = 1.0
    /// An entry unit that has been reconnecting this long gives its place to the next recorder.
    static let entryWait = 10.0

    /// Units that need a link for now, and until when.
    private(set) var demand: [String: Double] = [:]
    /// Units that ignored every attempt to clear them (alarm raised): no entry place until they are
    /// heard again by any route. A hung MIC 11 held a link for an hour (session 20).
    var givenUp: Set<String> = []

    /// The unit to be the only one linked: a sync's source.
    private(set) var solo: String?
    private var soloTold = false
    private var quietFrom: Double?
    private var soloEndFrom: Double?

    mutating func want(_ mac: String, until t: Double) { demand[mac] = max(demand[mac] ?? t, t) }
    func isWanted(_ mac: String, at t: Double) -> Bool { mac == solo || (demand[mac] ?? -.infinity) > t }

    /// nil puts the mesh back, once what was being sent is out and a quiet second has passed.
    mutating func setSolo(_ mac: String?, at t: Double) {
        if let mac {
            solo = mac
            soloTold = false
            quietFrom = nil
            soloEndFrom = nil
        } else if solo != nil, soloEndFrom == nil {
            soloEndFrom = t
        }
    }

    /// Links are about to be let go: ask nothing new of anyone.
    func isQuiet(links: Int) -> Bool { solo != nil && (soloEndFrom != nil || (quietFrom != nil && links > 1)) }

    struct Choice {
        var hold: Set<String>
        var entries: Set<String>
        /// The solo unit is now alone, for the first time.
        var alone: String?
    }

    /// `candidates`: units that can be linked to, in the order they come first.
    mutating func choose(_ candidates: [DeviceRecord], links: [String: UnitLink], audio: String?, budget: Int, at t: Double) -> Choice {
        demand = demand.filter { $0.value > t }
        let live = Set(candidates.map(\.mac))
        let unfinished = Set(links.values.filter { !$0.entry && $0.isUnfinished(at: t) }.map(\.mac))
        let onDemand = candidates.map(\.mac).filter { $0 == audio || demand[$0] != nil || unfinished.contains($0) }
        var entries = links.values.filter {
            $0.entry && live.contains($0.mac) && !givenUp.contains($0.mac) && ($0.phase.isLinked || t - $0.since < Self.entryWait)
        }.map(\.mac).sorted()
        for r in candidates where r.kind == .recorder && entries.count < Self.entries && !entries.contains(r.mac)
            && !onDemand.contains(r.mac) && !givenUp.contains(r.mac) {
            entries.append(r.mac)
        }
        if let from = soloEndFrom, t - from >= Self.quietBefore, links.values.allSatisfy(\.steps.isEmpty) || t - from > 5 {
            solo = nil
            soloEndFrom = nil
        }
        var choice = Choice(hold: [], entries: Set(entries))
        let held = Set(links.keys)
        if let solo, soloEndFrom != nil {
            choice.hold = held.union([solo])
        } else if let solo {
            // Every link is kept until the source is up and nothing is unfinished on the others.
            let up = links[solo].map { $0.phase == .polling || $0.phase == .streaming } ?? false
            let busy = links.values.contains { $0.mac != solo && ($0.isUnfinished(at: t)) }
            if !up || busy {
                quietFrom = nil
                choice.hold = held.union([solo])
            } else if held.count > 1 {
                if quietFrom == nil { quietFrom = t }
                choice.hold = t - quietFrom! < Self.quietBefore ? held : [solo]
            } else {
                choice.hold = [solo]
                if !soloTold, links[solo]?.steps.isEmpty ?? false {
                    soloTold = true
                    choice.alone = solo
                }
            }
        } else {
            var list = entries
            for mac in onDemand where !list.contains(mac) { list.append(mac) }
            choice.hold = Set(list.prefix(max(0, budget)))
        }
        return choice
    }
}
