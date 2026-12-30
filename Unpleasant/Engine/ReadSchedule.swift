import Foundation

/// What to ask of the units with no link of their own, and when. They are read through the entry
/// units, one frame naming them all. Slow on purpose (owner, 29 Dec 2026: hangs are worse than slow
/// reads, and our traffic is the suspected cause).
struct ReadSchedule {
    /// Recorders' status, seconds apart. The boxes get a turn of their own half way between: asked just
    /// after the recorders, in the thick of ten replies, all four went unread for up to 33 s (finding 170).
    static let every = 1.0
    /// The slow blocks, one a turn: name and battery, and one of settings, clock and card.
    static let slowEvery = 10.0
    static let slowBlocks: [Vega.Header] = [.recLive2, .general, .file3]
    /// A block a unit has never sent is asked of it alone, once a second, this many times at most: read
    /// only in its turn, one lost reply left a unit's settings unknown for another half minute.
    static let catchUpTries = 12
    /// Timecode boxes are read this often (owner), and again a second later, up to `boxTries` times,
    /// only if they didn't answer.
    static let boxesEvery = 60.0
    static let boxTries = 6

    private var last = -Double.infinity
    private var lastSlow = -Double.infinity
    private var slowRound = 0
    private var lookNext = false
    private var boxesNext = false
    private var boxRoundAt = -Double.infinity
    private var boxTriesLeft = 0
    private var boxesAskedAt = -Double.infinity
    private var boxesOftenUntil = -Double.infinity
    private var boxHeard: [String: Double] = [:]
    /// The blocks each unit has sent, and how often it was asked for a missing one.
    private var blocks: [String: Set<Vega.Header>] = [:]
    private var asked: [String: Int] = [:]
    /// Which entry unit's turn it is. Both halves of a round go through the same one.
    private(set) var round = 0

    mutating func readBoxes(until t: Double) { boxesOftenUntil = max(boxesOftenUntil, t) }
    mutating func heard(_ mac: String, _ block: Vega.Header, at t: Double) {
        if block == .tcLive { boxHeard[mac] = t }
        blocks[mac, default: []].insert(block)
    }

    func isDue(at t: Double) -> Bool { t - last >= Self.every / 2 - 0.001 }

    /// The blocks to ask for now and the nodes to name. `spare`: ids nobody heard lately has, to look for
    /// units that aren't answering to their saved one; empty when every unit is answering.
    mutating func next(at t: Double, recorders units: [Target], boxes: [Target], spare: [Int] = []) -> [(Vega.Header, [Int])] {
        last = t
        let recorders = units.map(\.node)
        defer {
            boxesNext.toggle()
            if !boxesNext { round += 1 }
        }
        guard boxesNext else { return recorders.isEmpty ? [] : [(.recLive1, recorders)] }
        var asks: [(Vega.Header, [Int])] = []
        let (due, names) = boxesDue(boxes, at: t)
        if !due.isEmpty { asks.append((.tcLive, due.map(\.node))) }
        if names { asks.append((.general2, due.map(\.node))) }
        if !recorders.isEmpty, t - lastSlow >= Self.slowEvery {
            lastSlow = t
            slowRound += 1
            asks.append((.general2, recorders))
            asks.append((Self.slowBlocks[slowRound % Self.slowBlocks.count], recorders))
            lookNext = !spare.isEmpty
        } else if lookNext, asks.count < 2 {
            lookNext = false
            if !spare.isEmpty { asks.append((.general2, spare)) }
        } else if asks.count < 2, let ask = missing(units, [.general2] + Self.slowBlocks) ?? missing(boxes, [.general2, .general]) {
            asks.append(ask)
        }
        return asks
    }

    /// One of these blocks that some answering units have never sent (a box's versions: not this minute), and which.
    private mutating func missing(_ units: [Target], _ wanted: [Vega.Header]) -> (Vega.Header, [Int])? {
        for block in wanted {
            let without = units.filter { u in
                blocks[u.mac].map { !$0.contains(block) } ?? false && asked[u.mac, default: 0] < Self.catchUpTries
            }
            guard !without.isEmpty else { continue }
            for u in without { asked[u.mac, default: 0] += 1 }
            return (block, without.map(\.node))
        }
        return nil
    }

    private mutating func boxesDue(_ boxes: [Target], at t: Double) -> (ask: [Target], names: Bool) {
        guard !boxes.isEmpty, t - boxesAskedAt >= 0.9 else { return ([], false) }
        let newRound = t - boxRoundAt >= Self.boxesEvery
        if newRound {
            boxRoundAt = t
            boxTriesLeft = Self.boxTries
            // Its versions once a minute too, in a free turn, so an update shows.
            for b in boxes where blocks[b.mac]?.remove(.general) != nil { asked[b.mac] = nil }
        }
        let waiting = boxTriesLeft > 0 ? boxes.filter { boxHeard[$0.mac] ?? -.infinity < boxRoundAt } : []
        let ask = t < boxesOftenUntil ? boxes : waiting
        guard !ask.isEmpty else { return ([], false) }
        boxTriesLeft -= 1
        boxesAskedAt = t
        return (ask, newRound)
    }
}
