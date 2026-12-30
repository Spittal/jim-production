import Foundation

/// `--measure <seconds>`: after a 30 s settle, counts each unit's status replies and the longest
/// gap between them for that long, prints a table and quits. For the link and stream tests in
/// docs/protocol/04-hardware-verification.md (session 17).
final class Measurement {
    static let settle = 30.0

    private struct Tally {
        var last: Double?
        var count = 0
        var longest = 0.0
        var packets = 0
        var lost = 0
        /// Readings with a timecode not among the last 16 seen: a reply that reaches us again
        /// by another link, or late through the mesh, is not a new reading.
        var fresh = 0
        var seen: [String] = []
        /// When the last new reading arrived, and whether the unit is silent now (hang hunt).
        var freshAt: Double?
        var silentSince: Double?
    }

    private var tallies: [String: Tally] = [:]
    /// `--record-test SECONDS`: Record All once the settle ends, Stop All that many seconds later,
    /// and every recorder's verdict change in the timeline (session 21).
    private let recordFor = CommandLine.arguments.firstIndex(of: "--record-test").flatMap {
        $0 + 1 < CommandLine.arguments.count ? Double(CommandLine.arguments[$0 + 1]) : nil
    }
    private var recordStage = 0
    /// `--set-clocks`: Set All Clocks once every recorder is read and none is rolling, with each
    /// clock's distance from the Mac's before and at the end (session 23).
    private let setClocks = CommandLine.arguments.contains("--set-clocks")
    private var clocksSet = false
    /// `--sync-to NAME`: Sync All to that unit, as its menu command does, with every unit's distance
    /// from it before and at the end (session 23).
    private let syncTo = CommandLine.arguments.firstIndex(of: "--sync-to").flatMap {
        $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil
    }
    private var syncAsked = false
    private var verdicts: [String: String] = [:]
    /// Our clock when the settle ended: a unit with no reading since then counts as silent from here.
    private var measuredFrom: Double?
    /// Timeline for `--measure`: audio turns, first audio of each turn, and status gaps over 5 s.
    private var events: [(t: Double, text: String)] = []
    private var turnMac: String?
    private var turnPackets = 0
    private var turnHeard = true
    /// `--meter-compare` (with `--audio-pin`): each status read's meter beside the loudest stream
    /// block seen since the read before, to learn whether the unit's meter holds peaks.
    private var streamMax: Float = -120
    private var streamMaxOld: Float = -120
    private var compareLast: Double?
    private var timer: Timer?
    private let started = ProcessInfo.processInfo.systemUptime

    init(fleet: Fleet, seconds: Double) {
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self else { return }
            let t = ProcessInfo.processInfo.systemUptime - started
            if t < Self.settle {
                // Start from the totals at the end of the settle.
                for r in fleet.recorders { tallies[r.id] = Tally(last: r.statusAt, packets: r.packets, lost: r.lostPackets) }
                for b in fleet.timecodes { tallies[b.id] = Tally(last: b.statusAt) }
                return
            }
            let clock = fleet.now()
            if measuredFrom == nil { measuredFrom = clock }
            if fleet.audioMac != turnMac {
                turnMac = fleet.audioMac
                let r = turnMac.flatMap { fleet.recorder($0) }
                turnPackets = r?.packets ?? 0
                turnHeard = false
                events.append((clock, "turn -> \(r?.name ?? "none")"))
            } else if !turnHeard, let r = turnMac.flatMap({ fleet.recorder($0) }), r.packets > turnPackets {
                turnHeard = true
                events.append((clock, "  audio from \(r.name)"))
            }
            if CommandLine.arguments.contains("--meter-compare"), let r = turnMac.flatMap({ fleet.recorder($0) }) {
                streamMax = max(streamMax, r.peakDB)
                if let at = r.statusAt, at != compareLast, let s = r.status {
                    compareLast = at
                    events.append((at, String(format: "  meter %4d   stream loudest since last read %6.1f, the read before %6.1f", -min(s.peakL, s.peakR), streamMax, streamMaxOld)))
                    streamMaxOld = streamMax
                    streamMax = -120
                }
            }
            for (id, at, code) in fleet.recorders.map({ ($0.id, $0.statusAt, $0.status?.timecode.text ?? "") })
                + fleet.timecodes.map({ ($0.id, $0.statusAt, $0.status?.timecode.text ?? "") }) {
                var y = tallies[id] ?? Tally()
                guard let at, at != y.last else { continue }
                if !y.seen.contains(code) {
                    y.freshAt = at
                    y.fresh += 1
                    y.seen.append(code)
                    if y.seen.count > 16 { y.seen.removeFirst() }
                }
                if let last = y.last, at - last > 5 {
                    let name = fleet.unit(id)?.name ?? id
                    events.append((last, String(format: "      gap %@ %.1f s (to %.1f)", name, at - last, at)))
                }
                if let last = y.last { y.longest = max(y.longest, at - last) }
                y.last = at
                y.count += 1
                tallies[id] = y
            }
            noteHangs(fleet, at: clock)
            if setClocks, !clocksSet {
                let checks = fleet.timecodeChecks()
                if checks.rolling.isEmpty, checks.unknown.isEmpty, fleet.recorders.allSatisfy({ $0.clock != nil }) {
                    clocksSet = true
                    printClocks(fleet, "before")
                    fleet.setAllClocks()
                }
            }
            if let syncTo, !syncAsked, let mac = fleet.units.first(where: { $0.name == syncTo })?.id {
                let checks = fleet.timecodeChecks()
                if checks.rolling.isEmpty, checks.unknown.isEmpty, fleet.canSync(through: mac) {
                    syncAsked = true
                    printOffsets(fleet, from: mac, "before")
                    fleet.syncAll(to: mac)
                }
            }
            if let recordFor, let from = measuredFrom {
                if recordStage == 0 {
                    recordStage = 1
                    events.append((clock, "RECORD ALL: \(fleet.startable.map(\.name).joined(separator: ", "))"))
                    fleet.setRecordingAll(true)
                } else if recordStage == 1, clock - from >= recordFor {
                    recordStage = 2
                    events.append((clock, "STOP ALL: \(fleet.stoppable.map(\.name).joined(separator: ", "))"))
                    fleet.setRecordingAll(false)
                }
                for r in fleet.recorders {
                    let h = r.health(now: clock)
                    let text = "\(h.verdict)" + (r.pending.map { " (\($0.recording ? "start" : "stop") not confirmed yet)" } ?? "")
                    if verdicts[r.id] != text {
                        verdicts[r.id] = text
                        events.append((clock, "  \(r.name): \(text)"))
                    }
                }
            }
            guard t >= Self.settle + seconds else { return }
            let now = fleet.now()
            if setClocks {
                let checks = fleet.timecodeChecks()
                print(clocksSet ? "clocks set" : "CLOCKS NOT SET: rolling \(checks.rolling), no fresh status \(checks.unknown)")
                printClocks(fleet, "after")
            }
            if let syncTo, let mac = fleet.units.first(where: { $0.name == syncTo })?.id {
                if !syncAsked { print("SYNC NOT ASKED FOR: \(fleet.timecodeChecks())") }
                printOffsets(fleet, from: mac, "after")
                for e in fleet.log.entries.suffix(12) { print("log \(e.level) \(e.text)") }
            }
            print("unit     link                 status/s  distinct/s  longest gap  since last  audio pkts  lost")
            func row(_ name: String, _ link: LinkPhase, _ id: String, _ packets: Int?, _ lost: Int?) {
                let y = tallies[id] ?? Tally()
                let audio = packets.map { "\($0 - y.packets)" } ?? "-"
                let dropped = lost.map { "\($0 - y.lost)" } ?? "-"
                let since = y.last.map { String(format: "%.1f", now - $0) } ?? "never"
                print(name.padding(toLength: 8, withPad: " ", startingAt: 0), link.text.padding(toLength: 20, withPad: " ", startingAt: 0),
                      String(format: "%8.2f  %10.2f  %11.1f  %10@  %10@  %@", Double(y.count) / seconds, Double(y.fresh) / seconds, y.longest, since as NSString, audio as NSString, dropped))
            }
            for r in fleet.recorders { row(r.name, r.link, r.id, r.packets, r.lostPackets) }
            for b in fleet.timecodes { row(b.name, b.link, b.id, nil, nil) }
            if CommandLine.arguments.contains("--timeline-events") {
                let zero = events.first?.t ?? 0
                for e in events.sorted(by: { $0.t < $1.t }) { print(String(format: "%6.1f %@", e.t - zero, e.text)) }
            }
            fflush(stdout)
            timer?.invalidate()
            if let close = fleet.transport?.close { close { exit(0) } } else { exit(0) }
        }
    }

    private func printOffsets(_ fleet: Fleet, from mac: String, _ when: String) {
        func one(_ name: String, _ offset: Double?, _ source: Double?, _ code: String?) {
            let off = offset.flatMap { o in source.map { String(format: "%+.2f s", o - $0) } } ?? "not measured"
            print("\(when) \(name): \(code ?? "-")  \(off)")
        }
        let source = fleet.timecodeBox(mac)?.timecodeOffset ?? fleet.recorder(mac)?.timecodeOffset
        for r in fleet.recorders { one(r.name, r.timecodeOffset, source, r.status?.timecode.text) }
        for b in fleet.timecodes { one(b.name, b.timecodeOffset, source, b.status?.timecode.text) }
        fflush(stdout)
    }

    private func printClocks(_ fleet: Fleet, _ when: String) {
        for r in fleet.recorders {
            print("\(when) \(r.name): \(r.clock?.text ?? "not read"), \(r.clockOffset.map { String(format: "%+.0f s", $0) } ?? "?") from the Mac's")
        }
        fflush(stdout)
    }

    /// The hang hunt: a recorder with no new reading for 15 s while at least half of the others
    /// had one in the last 5 s is printed at once, with the wall clock, to match against the
    /// trace; and again when it answers. A unit that hasn't answered since the settle counts as
    /// silent from the settle's end (MIC 11 hung across a relaunch and was missed, session 20).
    private func noteHangs(_ fleet: Fleet, at clock: Double) {
        let ids = fleet.recorders.map(\.id)
        let wall = DateFormatter()
        wall.dateFormat = "HH:mm:ss.SSS"
        for id in ids {
            var y = tallies[id] ?? Tally()
            guard let fresh = y.freshAt ?? measuredFrom else { continue }
            let others = ids.filter { $0 != id }
            let live = others.filter { o in tallies[o]?.freshAt.map { clock - $0 < 5 } ?? false }.count
            let name = fleet.unit(id)?.name ?? id
            if y.silentSince == nil, clock - fresh > Health.staleAfter, live * 2 >= others.count {
                y.silentSince = fresh
                let since = y.freshAt == nil ? "none since launch" : "no new reading since \(wall.string(from: Date(timeIntervalSinceNow: fresh - clock)))"
                print("HANG \(name): \(since) (\(fleet.unit(id)?.link.text ?? "?"))")
                fflush(stdout)
            } else if let since = y.silentSince, clock - fresh < 1 {
                y.silentSince = nil
                print(String(format: "BACK %@ at %@ after %.1f s", name, wall.string(from: Date()), clock - since))
                fflush(stdout)
            }
            tallies[id] = y
        }
    }
}
