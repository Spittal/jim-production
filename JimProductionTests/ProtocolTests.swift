import Observation
import AVFoundation
import Foundation
import Testing
@testable import JimProduction

private let net = NetworkID(hex: "5ADB74")!

@Suite struct Frames {
    @Test func identify() { #expect(Vega.identify(net).hex == "A0065ADB744F") }

    @Test func recordStart() {
        #expect(Vega.record(true, net: net, nodes: [1]).hex == "A31B5ADB74000001CC010000000000000000000000400000000D82")
    }

    @Test func nodeBitmap() {
        // Node n is bit n-1 of the big-endian bitmap.
        let f = [UInt8](Vega.read(.recLive1, net: net, nodes: [1, 2, 9]))
        #expect(Array(f[5..<8]) == [0x00, 0x01, 0x03])
    }

    @Test func networkConfig() {
        #expect(Vega.configure(net, macTail: [0xD0, 0x0C, 0x74], node: 4).hex == "A10A5ADB74D00C7404A8")
    }
}

@Suite struct Replies {
    /// MIC 10's RecLive1 from demo1.log.
    @Test func recLive1() throws {
        let b = [UInt8](hex: "B51E5ADB7404D00C744CFFFFC4F43A0000000E84CAF3002A11000000 12A6")!
        guard case .reply(let r) = Incoming.parse(b) else { Issue.record("not a reply"); return }
        #expect(r.node == 4 && r.macTail == [0xD0, 0x0C, 0x74] && r.error == 0)
        let s = RecorderStatus(recLive1: r.data)
        #expect(s.state == .stopped)
        #expect(s.remaining > 0)
    }

    @Test func general2Name() throws {
        let b = [UInt8](hex: "B51E5ADB7404D00C743DFFFF4D4943203130200030186200000000009C25")!
        guard case .reply(let r) = Incoming.parse(b) else { Issue.record("not a reply"); return }
        #expect(UnitInfo(general2: r.data).name == "MIC 10")
    }

    /// session25/ver1.log: MIC 1 after its update, MIC 3 before, and WIDE.
    @Test func firmwareVersions() {
        let read = { (h: String) in UnitVersions(general: [UInt8](hex: h.replacingOccurrences(of: " ", with: ""))!) }
        #expect(read("48 20 10 22 10 82 06 77 4b 35 01 20 4f 00")?.firmware == "2.2")
        #expect(read("48 20 10 20 10 82 06 77 4b 39 01 20 4f 00")?.firmware == "2.0")
        let box = read("a4 10 20 21 10 02 00 00 00 00 01 30 4f 00")
        #expect(box?.firmware == "2.1" && box?.hardware == "2.0" && box?.bluetooth == "2.36")
        #expect(read("00 00 00 00 00 00 00 00 00 00 00 00 00 00") == nil)
    }

    @Test func badChecksumRejected() {
        var b = [UInt8](hex: "B51E5ADB7404D00C743DFFFF4D4943203130200030186200000000009C25")!
        b[28] ^= 1
        #expect(NodeReply(b) == nil)
    }

    @Test func atGattUnwrap() {
        // `\r` and `\\` escapes, terminated by CR LF.
        let wrapped = Array("AT+GATT=".utf8) + [0xA3, 0x5C, 0x72, 0x5C, 0x5C, 0x01, 0x0D, 0x0A]
        #expect(Incoming.unwrapAT(wrapped) == [0xA3, 0x0D, 0x5C, 0x01])
    }

    /// Two big-packet replies from demo1.log: MIC 9's at 8.028 s, and MIC 11's at 13.993 s, which
    /// arrived with stray bytes near its end and a checksum that doesn't match.
    @Test func damagedBigPacketIsDropped() {
        let good = [UInt8](hex: "41542B474154543DA303810000000000000000C4244B00400000000E71C3F33C002510000B0012000000000000000000000000000000000000000000000000000000000000000000000000BB6D00040000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000890D0A")!
        let damaged = [UInt8](hex: "41542B474154543DA303810000000000000000C4844300400000000EC4CEF33C002510000B00120000000000000000000000000000000000000000000000000000000000000000000000004E6C000300000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000190091A0029100001900909110000001090000000000000000000000000000000D0A")!
        guard case .live(let big) = Incoming.parse(good) else { Issue.record("good packet not read"); return }
        #expect(big.gainL == 18)
        guard case .damaged = Incoming.parse(damaged) else { Issue.record("damaged packet was used"); return }
    }

    @Test func audioPacket() {
        let b: [UInt8] = [0x88, 0x88, 0x88, 0x88, 0x01, 0x02] + [UInt8](repeating: 0, count: 179)
        guard case .audio(let seq, let block) = Incoming.parse(b) else { Issue.record("not audio"); return }
        #expect(seq == 0x0102 && block.count == 164)
    }
}

@Suite struct TimecodeRolling {
    private func tc(_ h: Int, _ m: Int, _ s: Int, _ f: Int) -> Timecode {
        var t = Timecode(); t.hours = h; t.minutes = m; t.seconds = s; t.frames = f; return t
    }
    private let fps24 = FrameRate(index: 1, extended: 0)!
    private let fps25 = FrameRate(index: 2, extended: 0)!

    @Test func rateTable() {
        #expect(fps24.nominal == 24 && fps24.fps == 24 && fps24.text == "24 fps")
        #expect(FrameRate(index: 0, extended: 0)!.fps == 24000.0 / 1001)
        #expect(FrameRate(index: 4, extended: 0)!.dropFrame)
        #expect(FrameRate(index: 0, extended: 2)!.name == "48")
        #expect(FrameRate(index: 15, extended: 0) == nil)
    }

    /// WIDE's TcLive from tc1.log: rate index 1, extended 0.
    @Test func boxReportsItsRate() throws {
        let b = [UInt8](hex: "B51E5ADB74035B149054FFFF1100808034010 0C4751105260001000062EE".replacingOccurrences(of: " ", with: ""))!
        guard case .reply(let r) = Incoming.parse(b) else { Issue.record("not a reply"); return }
        #expect(TimecodeStatus(tcLive: r.data).frameRate == fps24)
    }

    @Test func adding() {
        #expect(tc(1, 2, 3, 23).adding(seconds: 1.0 / 24, rate: fps24) == tc(1, 2, 4, 0))
        #expect(tc(1, 2, 3, 23).adding(seconds: 0.04, rate: fps25) == tc(1, 2, 3, 24))
        #expect(tc(0, 59, 59, 20).adding(seconds: 1, rate: fps24) == tc(1, 0, 0, 20))
        #expect(tc(23, 59, 59, 23).adding(seconds: 1.0 / 24, rate: fps24) == tc(0, 0, 0, 0))
    }

    @Test func dropFrame() {
        let df = FrameRate(index: 4, extended: 0)!
        // 00:00:59;29 + 1 frame skips ;00 and ;01.
        #expect(tc(0, 0, 59, 29).adding(seconds: 1 / df.fps, rate: df) == tc(0, 1, 0, 2))
        // Every tenth minute keeps them.
        #expect(tc(0, 9, 59, 29).adding(seconds: 1 / df.fps, rate: df) == tc(0, 10, 0, 0))
        // An hour of 29.97 DF is 107892 frames and reads 01:00:00;00.
        #expect(tc(1, 0, 0, 0).frameCount(df) == 107_892)
        #expect(Timecode(frameCount: 107_892, rate: df) == tc(1, 0, 0, 0))
    }

    @Test func typedTimecodes() throws {
        #expect(GroupedText.pairs("103", separator: ":") == "10:3")
        #expect(GroupedText.pairs("10:30:0005 99", separator: ":") == "10:30:00:05")
        #expect(GroupedText.position(after: 2, in: "10:30") == 2)
        #expect(GroupedText.position(after: 3, in: "10:30") == 4)
        #expect(Timecode(typed: "10:30:00:05", rate: fps24) == tc(10, 30, 0, 5))
        for bad in ["", "10:30:00", "24:00:00:00", "10:60:00:00", "10:00:00:24", "1A:00:00:00"] {
            #expect(Timecode(typed: bad, rate: fps24) == nil)
        }
        let then = Date()
        #expect(TimecodeTarget.from(tc(23, 59, 59, 0), then).timecode(at: then.addingTimeInterval(2), rate: fps24) == tc(0, 0, 1, 0))
    }

    @Test func rollsBetweenReadsAndSnapsBack() {
        let roll = TimecodeRoll()
        roll.add(tc(10, 0, 0, 0), at: 100)
        // One read: not yet known to be running, so it shows the unit's number.
        #expect(roll.timecode(now: 100.5, rate: fps24) == tc(10, 0, 0, 0))
        roll.add(tc(10, 0, 0, 6), at: 100.25)
        #expect(roll.timecode(now: 100.75, rate: fps24) == tc(10, 0, 0, 18))
        // No rate read yet: the unit's number, not a guess.
        #expect(roll.timecode(now: 100.75, rate: nil) == tc(10, 0, 0, 6))
        // The next read wins, even behind the local count.
        roll.add(tc(10, 0, 0, 14), at: 100.75)
        #expect(roll.timecode(now: 100.75, rate: fps24) == tc(10, 0, 0, 14))
        // Stale: back to the unit's last real number.
        #expect(roll.timecode(now: 100.75 + Health.staleAfter + 0.1, rate: fps24) == tc(10, 0, 0, 14))
    }

    @Test func aRepeatedReadingDoesNotFreezeTheTimecode() {
        let roll = TimecodeRoll()
        roll.add(tc(10, 0, 0, 0), at: 100)
        roll.add(tc(10, 0, 1, 0), at: 101)
        roll.add(tc(10, 0, 1, 0), at: 101.8)
        #expect(roll.timecode(now: 102, rate: fps24) == tc(10, 0, 2, 0))
        // Still the same well after: it has stopped, and shows the unit's own number.
        roll.add(tc(10, 0, 1, 0), at: 104)
        #expect(roll.timecode(now: 104.5, rate: fps24) == tc(10, 0, 1, 0))
    }

    @Test func holdsStillWhenUnitIsNotRunning() {
        let roll = TimecodeRoll()
        roll.add(tc(1, 0, 0, 0), at: 0)
        roll.add(tc(1, 0, 0, 0), at: 0.25)
        #expect(roll.timecode(now: 2, rate: fps24) == tc(1, 0, 0, 0))
    }
}

@Suite struct ElapsedRolling {
    private func status(_ elapsed: Int, _ state: RecordState = .recording) -> RecorderStatus {
        var s = RecorderStatus()
        s.state = state
        s.elapsed = elapsed
        return s
    }

    /// Reports of whole seconds, 0.05 to 0.9 s late and unevenly spaced: the count goes up by one, about
    /// once a second, and never back.
    @Test func countsEvenlyThroughUnevenReports() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<50 {
            let roll = ElapsedRoll()
            let reports = (0..<60).map { i -> (t: Double, elapsed: Int) in
                let asked = Double(i) * 1.02 + .random(in: 0...0.3, using: &random)
                return (asked + .random(in: 0.05...0.9, using: &random), Int(asked))
            }.sorted { $0.t < $1.t }
            var next = 0, shown: [Int] = [], changedAt: [Double] = []
            for i in 0..<600 {
                let t = Double(i) / 10
                while next < reports.count, reports[next].t <= t { roll.add(status(reports[next].elapsed), at: reports[next].t); next += 1 }
                guard let s = roll.seconds(now: t) else { continue }
                if shown.last != s { shown.append(s); changedAt.append(t) }
            }
            #expect(zip(shown, shown.dropFirst()).allSatisfy { $1 == $0 + 1 })
            // Settled after the first ten reports.
            let steps = zip(changedAt, changedAt.dropFirst()).dropFirst(10).map { $1 - $0 }
            #expect(steps.allSatisfy { (0.4...1.15).contains($0) }, "\(steps)")
        }
    }

    @Test func theUnitHasTheLastWord() {
        let roll = ElapsedRoll()
        #expect(roll.seconds(now: 0) == nil)
        roll.add(status(10), at: 100)
        #expect(roll.seconds(now: 100) == 10 && roll.seconds(now: 102.5) == 12)
        // Ahead of the count: at once. Behind by more than a late report: back to it.
        roll.add(status(20), at: 103)
        #expect(roll.seconds(now: 103) == 20)
        roll.add(status(20), at: 106)
        #expect(roll.seconds(now: 106) == 20)
        // No reports: it stops counting.
        #expect(roll.seconds(now: 200) == 20 + Int(Health.sureFor))
        // A new take, and none.
        roll.add(status(0), at: 201)
        #expect(roll.seconds(now: 201) == 0)
        roll.add(status(0, .stopped), at: 202)
        #expect(roll.seconds(now: 202) == nil)
    }

    @Test func cardTimeHasNoSeconds() {
        #expect([201_786, 2559, 59, 0].map(cardTimeText) == ["56 h 03 min", "42 min", "under 1 min", "0 min"])
    }
}

@Suite struct Decoder {
    @Test func matchesReference() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures")
        let lines = try String(contentsOf: dir.appending(path: "monitor-blocks.txt"), encoding: .utf8).split(separator: "\n")
        let want = try Data(contentsOf: dir.appending(path: "monitor-expected.pcm")).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        let d = MonitorDecoder()
        for (i, line) in lines.enumerated() {
            #expect(d.decode([UInt8](hex: String(line))![...]) == Array(want[i * 320..<(i + 1) * 320]))
        }
    }
}

@Suite struct HealthRules {
    private func recording(elapsed: Int, remaining: Int = 3600) -> RecorderStatus {
        var s = RecorderStatus()
        s.state = .recording
        s.elapsed = elapsed
        s.remaining = remaining
        return s
    }

    @Test func verifiedWhileElapsedAdvances() {
        let o = RecorderObservation(statusAt: 10, status: recording(elapsed: 5), elapsedAdvancedAt: 9.5, recordingSeenAt: 4)
        #expect(Health.assess(o, now: 10.2).verdict == .recording)
    }

    @Test func stalledWhenElapsedFreezes() {
        // Card pulled: status still REC, error 0, elapsed frozen (session 11).
        let o = RecorderObservation(statusAt: 20, status: recording(elapsed: 15), elapsedAdvancedAt: 16, recordingSeenAt: 4)
        guard case .stalled = Health.assess(o, now: 20.1).verdict else { Issue.record("not stalled"); return }
    }

    @Test func staleIsNotStalled() {
        // No new status since 16: the data is old, which is a different problem from a frozen counter.
        let o = RecorderObservation(statusAt: 16, status: recording(elapsed: 15), elapsedAdvancedAt: 16, recordingSeenAt: 4)
        #expect(Health.assess(o, now: 16 + Health.lostAfter(recording: true) - 1).verdict == .recording)
        #expect(Health.assess(o, now: 16 + Health.lostAfter(recording: true) + 1).verdict == .lost(wasRecording: true))
    }

    @Test func checkingUntilElapsedAdvances() {
        let o = RecorderObservation(statusAt: 5, status: recording(elapsed: 0), recordingSeenAt: 5)
        #expect(Health.assess(o, now: 5).verdict == .checking)
        let later = RecorderObservation(statusAt: 8, status: recording(elapsed: 0), recordingSeenAt: 5)
        guard case .stalled = Health.assess(later, now: 8).verdict else { Issue.record("not stalled"); return }
    }

    @Test func jumpBackIsNotProgress() {
        // Card back in (fail1.log 46.3 s): elapsed jumps from 0 back to 37 while still REC.
        let r = Recorder(DeviceRecord(kind: .recorder, mac: "A4C138D00E0C", node: 1, name: "MIC 14"), logDirectory: nil)
        var s = recording(elapsed: 36)
        r.apply(status: s, at: 41)
        s.elapsed = 37
        r.apply(status: s, at: 42)
        let advanced = r.elapsedAdvancedAt
        s.elapsed = 0
        s.remaining = 0
        r.apply(status: s, at: 43)
        s.elapsed = 37
        s.remaining = 3600
        r.apply(status: s, at: 46.3)
        #expect(r.elapsedAdvancedAt == advanced)
        guard case .stalled = r.health(now: 46.3).verdict else { Issue.record("not stalled"); return }
    }

    @Test func noTimeLeft() {
        let o = RecorderObservation(statusAt: 10, status: recording(elapsed: 5, remaining: 0), elapsedAdvancedAt: 10, recordingSeenAt: 4)
        guard case .stalled = Health.assess(o, now: 10).verdict else { Issue.record("not stalled"); return }
    }

    @Test func lostWhileRecordingIsAnAlarm() {
        let o = RecorderObservation(statusAt: 10, status: recording(elapsed: 5), elapsedAdvancedAt: 10, recordingSeenAt: 4)
        let h = Health.assess(o, now: 10 + 15.1)
        #expect(h.verdict == .lost(wasRecording: true) && h.severity == .alarm)
        // One at rest is only stale by then, and lost at 30 s.
        let rest = RecorderObservation(statusAt: 10, status: RecorderStatus())
        #expect(Health.assess(rest, now: 10 + 15.1).verdict == .stopped && Health.assess(rest, now: 10 + 15.1).severity == .warning)
        #expect(Health.assess(rest, now: 10 + 30.1).verdict == .lost(wasRecording: false))
    }

    @Test func noSignalWhileRecording() {
        let o = RecorderObservation(statusAt: 10, status: recording(elapsed: 5), elapsedAdvancedAt: 10, recordingSeenAt: 4,
                                    audioExpected: true, audioAt: 10, quietSince: 10 - Health.audioProblemAfter)
        let h = Health.assess(o, now: 10)
        #expect(h.warnings.contains("No signal") && h.severity == .alarm)
    }
}

@Suite struct FleetCommands {
    private func fleet() -> Fleet {
        let devices = (1...3).map { (n: Int) in DeviceRecord(kind: .recorder, mac: "A4C138D0000\(n)", node: n, name: "MIC \(n)") }
            + [DeviceRecord(kind: .timecode, mac: "A4C138D00010", node: 9, name: "TC")]
        return Fleet(library: Library(network: NetworkID(hex: "5ADB74"), devices: devices), libraryURL: nil, logDirectory: nil,
                     clock: { 100 })
    }

    @Test func reorder() {
        let f = fleet()
        f.move("A4C138D00003", before: "A4C138D00001")
        #expect(f.recorders.map(\.name) == ["MIC 3", "MIC 1", "MIC 2"])
        f.move("A4C138D00003", before: nil)
        #expect(f.recorders.map(\.name) == ["MIC 1", "MIC 2", "MIC 3"])
        #expect(f.library.devices.map(\.name) == ["MIC 1", "MIC 2", "TC", "MIC 3"])
    }

    @Test func recordAllSkipsUnitsAlreadyRecording() {
        let f = fleet()
        let t = Group()
        f.transport = t
        var rolling = RecorderStatus()
        rolling.state = .recording
        rolling.remaining = 3600
        f.recorders[1].apply(status: rolling, at: 99)
        #expect(f.startable.map(\.name) == ["MIC 1", "MIC 3"])
        f.setRecordingAll(true)
        #expect(f.recorders.map { $0.pending?.recording } == [true, nil, true])
        #expect(f.stoppable.map(\.name) == ["MIC 2"])
    }

    private final class Group: Transport {
        var sent: [Command] = []
        func send(_ command: Command) { sent.append(command) }
    }

    /// Record All is one frame naming every unit it starts, not one command each (session 21:
    /// one each took 21 s for 14 units and raised false "not confirmed" alarms).
    @Test func recordAllIsOneFrameToAll() {
        let f = fleet()
        let t = Group()
        f.transport = t
        var rolling = RecorderStatus()
        rolling.state = .recording
        rolling.remaining = 3600
        f.recorders[1].apply(status: rolling, at: 99)
        f.setRecordingAll(true)
        #expect(t.sent.count == 1 && t.sent[0].targets.map(\.node) == [1, 3])
        #expect(t.sent[0].frames.map { $0.make([1, 3], .now) } == [.live(Vega.record(true, net: net, nodes: [1, 3]))])
        #expect(f.recorders.map { $0.pending?.recording } == [true, nil, true])
        // Refused by one, never sent to the other: both are said, neither stays "sending".
        t.sent[0].done(f.recorders[0].id, .refused(7))
        t.sent[0].done(f.recorders[2].id, .notSent("no link to send on"))
        #expect(f.recorders[0].alerts == ["Start refused by the unit: error 7"])
        #expect(f.recorders[2].alerts == ["Start not sent: no link to send on"])
        #expect(f.recorders.allSatisfy { $0.pending == nil })
    }
}

@Suite struct TimecodeSafety {
    private func fleet() -> Fleet {
        let devices = (1...2).map { (n: Int) in DeviceRecord(kind: .recorder, mac: "A4C138D0000\(n)", node: n, name: "MIC \(n)") }
        return Fleet(library: Library(network: NetworkID(hex: "5ADB74"), devices: devices), libraryURL: nil, logDirectory: nil,
                     clock: { 100 })
    }

    @Test func rollingBlocksSync() {
        let f = fleet()
        var s = RecorderStatus()
        s.remaining = 3600
        f.recorders[0].apply(status: s, at: 99.5)
        s.state = .recording
        f.recorders[1].apply(status: s, at: 99.5)
        let checks = f.timecodeChecks()
        #expect(checks.rolling == ["MIC 2"] && checks.unknown.isEmpty)
    }

    @Test func silentUnitsAreUnknown() {
        let f = fleet()
        var s = RecorderStatus()
        s.remaining = 3600
        f.recorders[0].apply(status: s, at: 99.5)
        #expect(f.timecodeChecks().unknown == ["MIC 2"])
    }

    @Test func clockRoundTrips() {
        let c = DeviceClock(Date(timeIntervalSince1970: 1_800_000_000))
        #expect(DeviceClock(general: c.encoded) == c)
        #expect(DeviceClock(general: [UInt8](repeating: 0, count: 14)) == nil)
    }
}

@Suite struct Lighting {
    @Test func fadeUpFromOffStartsDark() {
        let off = LightState(on: false, brightness: 80, colour: .white(kelvin: 5600, gm: 0))
        let night = LightState(on: true, brightness: 20, colour: .white(kelvin: 3200, gm: 0))
        #expect(off.blend(to: night, 0) == LightState(on: true, brightness: 0, colour: .white(kelvin: 3200, gm: 0)))
        #expect(off.blend(to: night, 0.5) == LightState(on: true, brightness: 10, colour: .white(kelvin: 3200, gm: 0)))
        #expect(off.blend(to: night, 1) == night)
    }

    @Test func fadeDownSwitchesOffAtTheEnd() {
        let day = LightState(on: true, brightness: 80, colour: .white(kelvin: 5600, gm: 0))
        let off = LightState(on: false, brightness: 0, colour: .white(kelvin: 5600, gm: 0))
        #expect(day.blend(to: off, 0.5) == LightState(on: true, brightness: 40, colour: .white(kelvin: 5600, gm: 0)))
        #expect(day.blend(to: off, 1).on == false)
    }

    @Test func fakeLightsStartOnDayAndStayOutOfTheLibrary() {
        let fleet = Fleet(library: Library(), libraryURL: nil, logDirectory: nil, clock: { 0 })
        fleet.addFakeLights()
        #expect(fleet.lights.count == 8)
        #expect(fleet.lights.allSatisfy { $0.controllable })
        #expect(fleet.library.devices.isEmpty)
        #expect(fleet.activeScene?.name == "Day")
        fleet.set(fleet.lights[0], to: LightState(on: false, brightness: 0, colour: .white(kelvin: 3200, gm: 0)))
        #expect(fleet.activeScene == nil)
    }

    @Test func newSceneTakesTheLightsAsTheyAre() {
        let fleet = Fleet(library: Library(), libraryURL: nil, logDirectory: nil, clock: { 0 })
        fleet.addFakeLights()
        fleet.set(fleet.lights[0], to: LightState(on: true, brightness: 50, colour: .white(kelvin: 4000, gm: 0)))
        let scene = fleet.newSceneFromLights()
        #expect(scene.name == "Scene 4")
        #expect(scene.lights[fleet.lights[0].id] == LightState(on: true, brightness: 50, colour: .white(kelvin: 4000, gm: 0)))
        #expect(fleet.activeScene?.id == scene.id)
    }

    @Test func zeroFadeCutsAtOnce() {
        let fleet = Fleet(library: Library(), libraryURL: nil, logDirectory: nil, clock: { 0 })
        fleet.addFakeLights()
        var night = fleet.scenes[1]
        night.fade = 0
        fleet.apply(night)
        #expect(fleet.fade == nil)
        #expect(fleet.lights[0].state == night.lights[fleet.lights[0].id])
    }
}

@Suite struct Alerts {
    @Test func uncommandedChangeRaisesAnAlert() {
        let record = DeviceRecord(kind: .recorder, mac: "A4C138D00E0C", node: 1, name: "MIC 14")
        let fleet = Fleet(library: Library(network: nil, devices: [record]), libraryURL: nil, logDirectory: nil, clock: { 0 })
        fleet.recorders[0].raise("Stopped recording, not from this app")
        #expect(fleet.urgent.map(\.name) == ["MIC 14"])
    }
}

@Suite struct Waveform {
    @Test func burstsAreSpreadEvenly() {
        let ring = WaveformRing()
        // 10 packets steadily, then 10 arriving in one burst 0.2 s later.
        for i in 0..<10 { ring.append(low: -0.1, high: 0.1, at: Double(i) * 0.02) }
        for _ in 0..<10 { ring.append(low: -0.1, high: 0.1, at: 0.38) }
        let times = ring.columns(since: 0).map(\.t)
        #expect(times.count == 20)
        for (a, b) in zip(times, times.dropFirst()) { #expect(abs(b - a - 0.02) < 1e-9) }
        #expect(times.allSatisfy { $0 <= 0.38 })
    }

    @Test func afterSilenceTheTraceRestartsNearArrival() {
        let ring = WaveformRing()
        ring.append(low: -0.1, high: 0.1, at: 0)
        ring.append(low: -0.1, high: 0.1, at: 5)
        // Not drawn back at 0.02 s, which would look like no silence at all.
        #expect(ring.columns(since: 1).map(\.t) == [5 - WaveformRing.delay])
    }
}

/// Neewer frames against the bytes published in docs/research/02-neewer-lights.md.
@Suite struct NeewerFrames {
    @Test func publishedFrames() {
        #expect(Neewer.power(true) == [0x78, 0x81, 0x01, 0x01, 0xFB])
        #expect(Neewer.power(false) == [0x78, 0x81, 0x01, 0x02, 0xFC])
        #expect(Neewer.powerQuery == [0x78, 0x85, 0x00, 0xFD])
    }

    @Test func whiteFormPerModel() {
        // 660 PRO: 2-byte form. CB120B: 5-byte form, green-magenta neutral (0x32).
        #expect(Neewer.white(brightness: 50, kelvin: 5600, model: .rgb660Pro) == Neewer.frame(0x87, [50, 56]))
        #expect(Neewer.white(brightness: 50, kelvin: 2700, model: .cb120b) == Neewer.frame(0x87, [50, 27, 0x32, 0, 0]))
        // Clamped to the model's range.
        #expect(Neewer.white(brightness: 150, kelvin: 2700, model: .rgb660Pro) == Neewer.frame(0x87, [100, 32]))
    }

    @Test func powerReply() {
        #expect(Neewer.parse([0x78, 0x02, 0x01, 0x01, 0x7C]) == .power(on: true))
        #expect(Neewer.parse([0x78, 0x02, 0x01, 0x02, 0x7D]) == .power(on: false))
        #expect(Neewer.parse([0x78, 0x02, 0x01, 0x01, 0x00]) == nil)
    }

    @Test func modelFromAdvertName() {
        #expect(LightModel(advertName: "NEEWER-RGB660 PRO") == .rgb660Pro)
        #expect(LightModel(advertName: "NW-20230112&ABC123") == .cb120b)
        #expect(LightModel(advertName: "NEEWER-SL80") == nil)
    }
}

@Suite struct LightPacing {
    /// Every frame the sender gives over `seconds`, asked every 50 ms like the radio's tick.
    private func run(_ s: inout LightSender, from t0: Double, seconds: Double, ready: Bool = true) -> [(Double, [UInt8])] {
        steps(&s, from: t0, seconds: seconds, ready: ready).compactMap { t, step in step.frame.map { (t, $0) } }
    }

    private func steps(_ s: inout LightSender, from t0: Double, seconds: Double, ready: Bool = true) -> [(Double, LightSender.Step)] {
        var out: [(Double, LightSender.Step)] = []
        var t = t0
        while t < t0 + seconds - 1e-9 {
            out.append((t, s.step(at: t, ready: ready)))
            t += 0.05
        }
        return out
    }

    @Test func switchingOnSendsLevelPowerLevelThenRepeatsAndAsks() {
        var s = LightSender(model: .rgb660Pro)
        s.set(LightState(on: true, brightness: 40, colour: .white(kelvin: 4000, gm: 0)))
        let white = Neewer.white(brightness: 40, kelvin: 4000, model: .rgb660Pro)
        let out = steps(&s, from: 0, seconds: 3).map(\.1)
        #expect(out.compactMap(\.frame) == [white, Neewer.power(true), white, white, Neewer.powerQuery])
        #expect(out.compactMap(\.settled) == [LightState(on: true, brightness: 40, colour: .white(kelvin: 4000, gm: 0))])
    }

    @Test func neverFasterThanTheInterval() {
        var s = LightSender(model: .cb120b)
        var times: [Double] = []
        var t = 0.0
        // A 3 s fade stepped every 50 ms: far more values than the light is sent.
        for i in 0..<60 {
            s.set(LightState(on: true, brightness: i, colour: .white(kelvin: 4000, gm: 0)))
            if s.step(at: t, ready: true).frame != nil { times.append(t) }
            t += 0.05
        }
        #expect(zip(times, times.dropFirst()).allSatisfy { $1 - $0 >= LightSender.interval - 1e-9 })
        #expect(times.count <= Int(3 / LightSender.interval) + 1)
    }

    @Test func latestValueWins() {
        var s = LightSender(model: .rgb660Pro)
        s.set(LightState(on: true, brightness: 10, colour: .white(kelvin: 5600, gm: 0)))
        _ = run(&s, from: 0, seconds: 2)
        // Three changes before the next slot: only the last goes out.
        for b in [20, 30, 40] { s.set(LightState(on: true, brightness: b, colour: .white(kelvin: 5600, gm: 0))) }
        let frames = run(&s, from: 2, seconds: 1).map(\.1)
        #expect(frames.first == Neewer.white(brightness: 40, kelvin: 5600, model: .rgb660Pro))
        #expect(!frames.contains(Neewer.white(brightness: 20, kelvin: 5600, model: .rgb660Pro)))
    }

    @Test func sameValueIsNotSentAgain() {
        var s = LightSender(model: .rgb660Pro)
        let state = LightState(on: true, brightness: 10, colour: .white(kelvin: 5600, gm: 0))
        s.set(state)
        _ = run(&s, from: 0, seconds: 2)
        s.set(state)
        #expect(run(&s, from: 2, seconds: 2).isEmpty)
    }

    @Test func offIsSentTwice() {
        var s = LightSender(model: .cb120b)
        s.set(LightState(on: false, brightness: 0, colour: .white(kelvin: 4000, gm: 0)))
        #expect(run(&s, from: 0, seconds: 2).map(\.1) == [Neewer.power(false), Neewer.power(false), Neewer.powerQuery])
    }

    @Test func waitsForBluetooth() {
        var s = LightSender(model: .cb120b)
        s.set(LightState(on: false, brightness: 0, colour: .white(kelvin: 4000, gm: 0)))
        #expect(run(&s, from: 0, seconds: 1, ready: false).isEmpty)
        #expect(!run(&s, from: 1, seconds: 1).isEmpty)
    }
}

/// Records what the fleet asks of the radio.
private final class LightTransport: Transport {
    var sent: [(String, LightState)] = []
    func setLight(_ id: String, to state: LightState) { sent.append((id, state)) }
}

@Suite struct RealLights {
    private static let id = "11111111-2222-3333-4444-555555555555"

    private func fleet(model: LightModel? = .rgb660Pro) -> (Fleet, LightTransport, Light) {
        let record = DeviceRecord(kind: .light, mac: Self.id, node: nil, name: "KEY", model: model)
        let f = Fleet(library: Library(network: nil, devices: [record]), libraryURL: nil, logDirectory: nil, clock: { 0 })
        let t = LightTransport()
        f.transport = t
        return (f, t, f.lights[0])
    }

    private let day = LightState(on: true, brightness: 80, colour: .white(kelvin: 5600, gm: 0))

    @Test func aSceneForAnUnlinkedLightIsSentWhenItLinks() {
        let (f, t, l) = fleet()
        f.apply(LightScene(name: "Day", fade: 0, lights: [l.id: day]))
        #expect(t.sent.isEmpty)
        #expect(l.state == day)
        // Connected but not ready for commands yet.
        f.linkChanged(l.id, .discovering, note: nil)
        #expect(t.sent.isEmpty)
        f.linkChanged(l.id, .polling, note: nil)
        #expect(t.sent.count == 1 && t.sent[0].1 == day)
    }

    @Test func aLightNeverSetIsLeftAloneWhenItLinks() {
        let (f, t, l) = fleet()
        f.linkChanged(l.id, .polling, note: nil)
        #expect(t.sent.isEmpty && l.state == nil)
    }

    @Test func unknownModelIsNotSent() {
        let (f, t, l) = fleet(model: nil)
        f.linkChanged(l.id, .polling, note: nil)
        f.set(l, to: day)
        #expect(t.sent.isEmpty)
    }

    @Test func unknownStateCutsInsteadOfFading() {
        let (f, t, l) = fleet()
        f.linkChanged(l.id, .polling, note: nil)
        f.apply(LightScene(name: "Day", fade: 5, lights: [l.id: day]))
        #expect(t.sent.count == 1 && t.sent[0].1 == day)
        #expect(l.state == day)
    }

    @Test func aLostLinkKeepsTheSettingAndSendsItAgain() {
        let (f, t, l) = fleet()
        f.linkChanged(l.id, .polling, note: nil)
        f.set(l, to: day)
        f.lightDelivered(l.id, day)
        f.lightReported(l.id, on: true, at: 0)
        f.linkChanged(l.id, .connecting(attempt: 2), note: nil)
        // Kept, but no longer known to be what the light shows.
        #expect(l.state == day && l.delivered == nil && l.reportedOn == nil)
        f.linkChanged(l.id, .discovering, note: nil)
        f.linkChanged(l.id, .polling, note: nil)
        #expect(t.sent.map(\.1) == [day, day])
    }

    @Test func aLightLostMidFadeComesBackAtTheScene() {
        let (f, t, l) = fleet()
        let night = LightState.white(20, 3200)
        f.linkChanged(l.id, .polling, note: nil)
        f.set(l, to: day)
        f.apply(LightScene(name: "Night", fade: 5, lights: [l.id: night]))
        f.linkChanged(l.id, .connecting(attempt: 2), note: nil)
        #expect(l.state == night && f.fade?.from.isEmpty == true)
        f.linkChanged(l.id, .polling, note: nil)
        #expect(t.sent.last?.1 == night)
    }

    @Test func allOffReachesALightThatIsNotLinked() {
        let (f, t, l) = fleet()
        f.restore(LightFile(settings: [l.id: day]))
        f.allLightsOff()
        #expect(t.sent.isEmpty && l.state?.on == false && l.state?.brightness == 80)
        f.linkChanged(l.id, .polling, note: nil)
        #expect(t.sent.count == 1 && t.sent[0].1.on == false)
        f.allLightsOn()
        #expect(t.sent.last?.1 == day)
    }

    @Test func settingsAreSavedWithAFadesTargetAndBadFilesFail() throws {
        let (f, _, l) = fleet()
        let night = LightState.white(20, 3200)
        f.linkChanged(l.id, .polling, note: nil)
        f.set(l, to: day)
        f.apply(LightScene(name: "Night", fade: 5, lights: [l.id: night]))
        // Part way through a fade, what is saved is where it is going.
        #expect(f.lightSettings == [l.id: night])
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let url = dir.appending(path: "Lights.json")
        f.lightsURL = url
        f.saveLightSettings()
        #expect(try LightFile.load(from: url)?.settings == [l.id: night])
        // A new launch: the file gives each light its setting before it links.
        let (g, t, m) = fleet()
        g.restore(try #require(try LightFile.load(from: url)))
        g.linkChanged(m.id, .polling, note: nil)
        #expect(t.sent.map(\.1) == [night])
        try Data("{".utf8).write(to: url)
        #expect(throws: (any Error).self) { try LightFile.load(from: url) }
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func aRemovedLightIsNoLongerSaved() {
        let (f, _, l) = fleet()
        f.restore(LightFile(settings: [l.id: day]))
        f.remove(l.id)
        #expect(f.lightSettings.isEmpty)
    }

    @Test func removingALightTakesItOutOfScenes() {
        let (f, _, l) = fleet()
        f.scenes = [LightScene(name: "Day", lights: [l.id: day])]
        f.remove(l.id)
        #expect(f.scenes[0].lights.isEmpty)
    }

    @Test func scenesRoundTripAndBadFilesFail() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let url = dir.appending(path: "Scenes.json")
        let file = SceneFile(scenes: [LightScene(name: "Day", fade: 2, lights: [Self.id: day])])
        try file.save(to: url)
        #expect(try SceneFile.load(from: url)?.scenes == file.scenes)
        try Data("{".utf8).write(to: url)
        #expect(throws: (any Error).self) { try SceneFile.load(from: url) }
        try? FileManager.default.removeItem(at: dir)
    }
}

@Suite struct Rejoin {
    private let net = NetworkID(bytes: [0x5A, 0xDB, 0x74])

    /// A reset TC-1's advert as seen on 16 Dec 2026: node FF, network FF FF FF.
    private func resetWide() -> Discovered {
        let mfg = [UInt8](hex: "F603B031DE010000000110A5625B1490FFFFFFFF5749444520202001 5D".replacingOccurrences(of: " ", with: ""))!
        let a = DeityAdvert(mfg)!
        return Discovered(id: a.mac, kind: .timecode, name: a.name, advert: a, rssi: -51, seenAt: 0)
    }

    @Test func resetAdvertDecodes() {
        let d = resetWide()
        #expect(d.advert?.isUnconfigured == true && d.id == "10A5625B1490" && d.name == "WIDE")
    }

    @Test func reusesTheOldNodeUnlessAnotherUnitHoldsIt() {
        let wide = DeviceRecord(kind: .timecode, mac: "10A5625B1490", node: 3, name: "WIDE")
        let f = Fleet(library: Library(network: net, devices: [wide]), libraryURL: nil, logDirectory: nil, clock: { 0 })
        f.advert(resetWide())
        #expect(f.resetAdvert(wide.mac) != nil)
        #expect(f.nodeHolder(for: wide.mac) == nil)

        let mic = DeviceRecord(kind: .recorder, mac: "A4C138D00000", node: 3, name: "MIC 1")
        let g = Fleet(library: Library(network: net, devices: [wide, mic]), libraryURL: nil, logDirectory: nil, clock: { 0 })
        #expect(g.nodeHolder(for: wide.mac) == "MIC 1")
    }
}

/// Join on 16 Dec 2026 sent MIC 1 node 8, then node 9 five seconds later, before it advertised
/// node 8; MIC 2 was then given node 9 too. Add now joins in one step, saving the node id first.
@Suite struct Joining {
    private let net = NetworkID(bytes: [0x5A, 0xDB, 0x74])

    /// An unconfigured PR-2's advert, as `Rejoin.resetWide` but product 05 and node FF.
    private func unconfigured(_ mac: String, _ name: String) -> Discovered {
        let nameHex = name.padding(toLength: 7, withPad: " ", startingAt: 0).utf8.map { String(format: "%02X", $0) }.joined()
        let a = DeityAdvert([UInt8](hex: "F603B031DE0100000005" + mac + "FFFFFFFF" + nameHex + "015D")!)!
        return Discovered(id: a.mac, kind: .recorder, name: a.name, advert: a, rssi: -50, seenAt: 0)
    }

    private final class Joins: Transport {
        var sent: [(mac: String, node: Int)] = []
        func join(mac: String, network: NetworkID, node: Int) { sent.append((mac, node)) }
    }

    private func fleet(_ devices: [DeviceRecord] = []) -> (Fleet, Joins) {
        let f = Fleet(library: Library(network: net, devices: devices), libraryURL: nil, logDirectory: nil, clock: { 0 })
        let joins = Joins()
        f.transport = joins
        return (f, joins)
    }

    @Test func addSavesTheNodeShowsTheCardAndJoins() {
        let (f, joins) = fleet()
        let mic1 = unconfigured("A4C138D00FF5", "MIC 1")
        f.advert(mic1)
        f.add(mic1)
        #expect(f.library.devices.first?.node == 1)
        #expect(f.recorder(mic1.id)?.link == .joining(node: 1))
        #expect(joins.sent.map(\.node) == [1])
    }

    @Test func joinIsSentOnceWhileWaiting() {
        let (f, joins) = fleet()
        let mic1 = unconfigured("A4C138D00FF5", "MIC 1")
        f.advert(mic1)
        f.add(mic1)
        f.add(mic1)
        f.join(mic1.id)
        #expect(joins.sent.count == 1)
    }

    @Test func theNextUnitGetsTheNextNode() {
        let (f, joins) = fleet()
        let mic1 = unconfigured("A4C138D00FF5", "MIC 1"), mic2 = unconfigured("A4C138D00F62", "MIC 2")
        f.advert(mic1)
        f.advert(mic2)
        f.add(mic1)
        f.add(mic2)
        #expect(joins.sent.map(\.node) == [1, 2])
    }

    @Test func aFailedJoinRetriesWithTheSameNode() {
        let (f, joins) = fleet()
        let mic1 = unconfigured("A4C138D00FF5", "MIC 1")
        f.advert(mic1)
        f.add(mic1)
        f.linkChanged(mic1.id, .failed("Not on any network"), note: nil)
        f.join(mic1.id)
        #expect(joins.sent.map(\.node) == [1, 1])
    }

    @Test func aResetUnitIsJoinedAgainWithoutAskingAndGetsAFreeNodeIfItsOwnIsTaken() {
        let other = DeviceRecord(kind: .recorder, mac: "A4C138D00F62", node: 1, name: "MIC 2")
        let mine = DeviceRecord(kind: .recorder, mac: "A4C138D00FF5", node: 1, name: "MIC 1")
        let (f, joins) = fleet([other, mine])
        f.advert(unconfigured(mine.mac, "MIC 1"))
        #expect(joins.sent.map(\.node) == [2])
        #expect(f.library.devices.first { $0.mac == mine.mac }?.node == 2)
    }

    @Test func autoJoinStopsAfterThreeTries() {
        final class Clock { var t = 0.0 }
        let clock = Clock()
        let mine = DeviceRecord(kind: .recorder, mac: "A4C138D00FF5", node: 1, name: "MIC 1")
        let f = Fleet(library: Library(network: net, devices: [mine]), libraryURL: nil, logDirectory: nil, clock: { clock.t })
        let joins = Joins()
        f.transport = joins
        for _ in 0..<6 {
            var d = unconfigured(mine.mac, "MIC 1")
            d.seenAt = clock.t
            f.advert(d)
            f.linkChanged(mine.mac, .failed("Not on any network"), note: nil)
            clock.t += 20
        }
        #expect(joins.sent.count == Fleet.autoJoinTries)
    }
}

/// Setting frames against the ones sent to MIC 9 (node 7) in sessions 9 and 13, every one confirmed
/// by read-back on hardware.
@Suite struct SettingFrames {
    private func hex(_ s: UnitSetting) -> String { s.packet(net: net, node: 7).data.hex }

    @Test func liveSettingsMatchTheLogs() {
        #expect(hex(.name("TEST 9")) == "A31B5ADB74000040BD80005445535420392000000000000000F693")
        #expect(hex(.colour(2)) == "A31B5ADB74000040CC0040000000000000000000000008000014CF")
        #expect(hex(.recordMode(2)) == "A31B5ADB74000040CC002000000000000000000000004000002CFF")
        #expect(hex(.outputMode(1)) == "A31B5ADB74000040CC00020000000000000000000000001000DE63")
        #expect(hex(.inputMode(1)) == "A31B5ADB74000040CC00080000000000000000000000000100D551")
        #expect(hex(.batteryType(3)) == "A31B5ADB74000040BD004000000000000000000000600000005D61")
        #expect(hex(.standby(2)) == "A31B5ADB74000040BC04000000000000000000000002000000C22B")
        #expect(hex(.language(2)) == "A31B5ADB74000040BC40000000000000020000000000000000FEA3")
        #expect(hex(.channels(1)) == "A31B5ADB74000040CD10000010000000000000000000000000ED81")
        #expect(hex(.bitDepth(2)) == "A31B5ADB74000040CD400020000000000000000000000000002D01")
        #expect(hex(.monitorVolume(5)) == "A31B5ADB74000040CD00200000000000000500000000000000F28B")
        #expect(hex(.gain(18)) == "A31B5ADB74000040CD005000000000001200120000000000004129")
        #expect(hex(.timecodeMode(3)) == "A31B5ADB74000040BD02000000000000000000003000000000EF85")
        #expect(hex(.userBits([0xAA, 0xBB, 0xCC, 0xDD])) == "A31B5ADB74000040D40008000000000000000000AABBCCDD00EA7B")
        #expect(hex(.findMe(true)) == "A31B5ADB74000040D400020000000000000000000000000004DA5B")
    }

    @Test func namesArePaddedToSevenCharacters() {
        #expect(UnitSetting.padded("MIC 1") == "MIC 1  ")
        #expect(UnitSetting.padded("TOOLONGNAME") == "TOOLONG")
        #expect(SettingParse.name("TOOLONGX") == nil)
        #expect(SettingParse.userBits("11:05:26:00") == .userBits([0x11, 0x05, 0x26, 0x00]))
    }

    /// trk3.log 4.599 s: low cut back to 75 Hz, from a slot reading 100 Hz.
    @Test func lowCutWriteMatchesTheLog() throws {
        var load = [UInt8](hex: "A302828000000000000000" + "3C0000600012866400000000" + "0000")!
        load += [UInt8](repeating: 0, count: 185 - load.count)
        load[184] = load[0..<184].checksum
        guard case .track(let t) = Incoming.parse(load) else { Issue.record("track not read"); return }
        #expect(t.lowCutHz == 100 && t.limiterOn && t.limiterThreshold == -6)
        let logged = "A3828280000000000000003C0000600012864B000000000040" + String(repeating: "00", count: 154) + "1000000000F6"
        #expect(UnitSetting.lowCut(75, current: t).packet(net: net, node: 7) == .big(Data([UInt8](hex: logged)!)))
    }
}

@Suite struct SettingChanges {
    private final class Sent: Transport {
        var commands: [Command] = []
        func send(_ command: Command) { commands.append(command) }
    }

    private func setUp() -> (Fleet, Recorder, Sent) {
        let mic = DeviceRecord(kind: .recorder, mac: "A4C138D00001", node: 1, name: "MIC 1")
        let f = Fleet(library: Library(network: net, devices: [mic]), libraryURL: nil, logDirectory: nil, clock: { 100 })
        let sent = Sent()
        f.transport = sent
        let r = f.recorders[0]
        r.link = .relayed
        r.modes = RecorderModes(recLive1: Vega.zeros(14))
        r.apply(settings: RecorderSettings(recLive2: [0x25, 0x10, 0, 0, 0, 18, 9, 18] + Vega.zeros(6)))
        var s = RecorderStatus()
        s.remaining = 3600
        r.apply(status: s, at: 99)
        return (f, r, sent)
    }

    @Test func confirmedByReadBack() {
        let (f, r, sent) = setUp()
        f.change(.colour(4), on: r.id)
        #expect(sent.commands.count == 1 && r.pendingSettings[.colour]?.want == "Cyan")
        r.checkingSettings { r.modes?.colour = 4 }
        sent.commands[0].done(r.id, .confirmed)
        #expect(r.pendingSettings.isEmpty && r.alerts.isEmpty)
        #expect(r.log.entries.filter { $0.text == "Colour confirmed by the unit: Cyan" }.count == 1)
    }

    @Test func uncommandedChangeRaisesAnAlarm() {
        let (_, r, _) = setUp()
        r.checkingSettings {
            r.modes?.recordMode = 0
            r.apply(settings: RecorderSettings(recLive2: [0x25, 0x10, 0, 0, 0, 21, 9, 21] + Vega.zeros(6)))
        }
        #expect(r.alerts.contains("Gain changed on the unit from 18 dB to 21 dB, not from this app"))
    }

    @Test func onlyGainAndVolumeDuringATake() {
        let (f, r, sent) = setUp()
        var s = RecorderStatus()
        s.state = .recording
        s.remaining = 3600
        r.apply(status: s, at: 99.5)
        f.change(.colour(4), on: r.id)
        f.change(.name("NEW"), on: r.id)
        #expect(sent.commands.isEmpty)
        f.change(.gain(21), on: r.id)
        #expect(sent.commands.count == 1)
    }
}

/// Colour, effects and tint (docs/protocol/05-neewer.md).
@Suite struct LightColours {
    @Test func colourAndEffectFrames() {
        // NeewerLite's documented example: hue 268 (0C 01), saturation 50, intensity 50, sum 73.
        #expect(Neewer.hsi(hue: 268, saturation: 50, brightness: 50) == [0x78, 0x86, 0x04, 0x0C, 0x01, 0x32, 0x32, 0x73])
        #expect(Neewer.effect(.candle, brightness: 50) == Neewer.frame(0x88, [50, 6]))
        // CB120B tint rides in the 5-byte white frame, offset by 50.
        #expect(Neewer.white(brightness: 50, kelvin: 5600, gm: 10, model: .cb120b) == Neewer.frame(0x87, [50, 56, 60, 0, 0]))
        #expect(Neewer.white(brightness: 50, kelvin: 5600, gm: -80, model: .cb120b) == Neewer.frame(0x87, [50, 56, 0, 0, 0]))
    }

    @Test func everyOutputReadsBack() {
        let cases: [(LightState, LightModel, Neewer.Command)] = [
            (.white(30, 4000), .rgb660Pro, .white(brightness: 30, kelvin: 4000, gm: nil)),
            (.white(30, 4000, gm: -5), .cb120b, .white(brightness: 30, kelvin: 4000, gm: -5)),
            (LightState(on: true, brightness: 70, colour: .colour(hue: 300, saturation: 80)), .rgb660Pro, .hsi(hue: 300, saturation: 80, brightness: 70)),
            (LightState(on: true, brightness: 20, colour: .effect(.lightning)), .rgb660Pro, .effect(7, brightness: 20)),
        ]
        for (state, model, command) in cases {
            #expect(Neewer.command(Neewer.output(state, model: model)) == command)
        }
        #expect(Neewer.command(Neewer.power(false)) == .power(on: false))
        #expect(Neewer.command(Neewer.powerQuery) == .powerQuery)
        #expect(Neewer.parse(Neewer.powerReply(on: true)) == .power(on: true))
        #expect(Neewer.command([0x78, 0x81, 0x01, 0x01, 0x00]) == nil)
    }

    @Test func modelsOnlyTakeWhatTheyCanShow() {
        let red = LightState(on: true, brightness: 50, colour: .colour(hue: 0, saturation: 100))
        #expect(LightModel.cb120b.fit(red) == nil)
        #expect(LightModel.cb120b.fit(LightState(on: true, brightness: 50, colour: .effect(.party))) == nil)
        #expect(LightModel.rgb660Pro.fit(red) == red)
        // The 660 PRO has no tint; ranges are clamped.
        #expect(LightModel.rgb660Pro.fit(.white(120, 9000, gm: 20)) == .white(100, 5600))
    }

    @Test func hueFadesTheShortWayRound() {
        let a = LightState(on: true, brightness: 50, colour: .colour(hue: 350, saturation: 100))
        let b = LightState(on: true, brightness: 50, colour: .colour(hue: 10, saturation: 100))
        #expect(a.blend(to: b, 0.5).colour == .colour(hue: 0, saturation: 100))
        #expect(a.blend(to: b, 0.25).colour == .colour(hue: 355, saturation: 100))
    }

    @Test func changingKindSwitchesAtTheStartAndFadesBrightness() {
        let white = LightState.white(80, 5600)
        let red = LightState(on: true, brightness: 20, colour: .colour(hue: 0, saturation: 100))
        #expect(white.blend(to: red, 0.5) == LightState(on: true, brightness: 50, colour: red.colour))
        #expect(white.blend(to: .white(40, 3600, gm: 0), 0.5) == .white(60, 4600))
    }

    @Test func aSenderIgnoresWhatItsModelCantShow() {
        var s = LightSender(model: .cb120b)
        s.set(LightState(on: true, brightness: 50, colour: .colour(hue: 0, saturation: 100)))
        #expect(s.target == nil)
    }

    @Test func silentPowerChecksAreReportedOnce() {
        var s = LightSender(model: .cb120b)
        var silent = 0
        for i in 0..<5 {
            s.askPower()
            for t in stride(from: Double(i) * 10, to: Double(i) * 10 + 1, by: 0.05) where s.step(at: t, ready: true).powerSilent { silent += 1 }
        }
        #expect(silent == 1)
        var answered = LightSender(model: .rgb660Pro)
        answered.heardPower()
        for i in 0..<5 {
            answered.askPower()
            #expect(!answered.step(at: Double(i), ready: true).powerSilent)
        }
    }
}

/// The `--fake-lights` rig: eight mock panels behind the real sender.
@Suite struct MockRig {
    private final class Clock { var t = 0.0 }

    private func rig() -> (Fleet, Clock) {
        let clock = Clock()
        let fleet = Fleet(library: Library(), libraryURL: nil, logDirectory: nil, clock: { clock.t })
        fleet.addFakeLights()
        return (fleet, clock)
    }

    /// Runs the mocks' 50 ms tick, and the fleet's fade step every 100 ms, for `seconds`.
    private func run(_ fleet: Fleet, _ clock: Clock, _ seconds: Double) {
        let end = clock.t + seconds
        var n = 0
        while clock.t < end {
            clock.t += 0.05
            n += 1
            if n.isMultiple(of: 2), fleet.fade != nil { fleet.stepFade() }
            fleet.mockLights?.tick()
        }
    }

    private func warnings(_ fleet: Fleet) -> [String] {
        fleet.lights.flatMap { l in l.log.entries.filter { $0.level == .warning }.map { "\(l.name): \($0.text)" } }
    }

    @Test func panelsShowWhatWasSentAndNothingIsFlooded() {
        let (fleet, clock) = rig()
        run(fleet, clock, 3)
        for l in fleet.lights {
            #expect(l.mockShows == l.state, "\(l.name)")
            #expect(l.delivered == l.state, "\(l.name)")
        }
        #expect(warnings(fleet).isEmpty, "\(warnings(fleet))")
    }

    @Test func aColourFadeReachesThePanels() {
        let (fleet, clock) = rig()
        run(fleet, clock, 3)
        let red = fleet.scenes.first { $0.name == "Red" }!
        fleet.apply(red)
        run(fleet, clock, red.fade + 3)
        #expect(fleet.activeScene?.name == "Red")
        for l in fleet.lights {
            // A light in standby keeps its last brightness; only power is sent.
            #expect(l.mockShows?.on == l.state?.on, "\(l.name)")
            if l.model == .cb120b { #expect(l.mockShows?.on == false) }
            else { #expect(l.mockShows?.colour == .colour(hue: 0, saturation: 100)) }
        }
        #expect(warnings(fleet).isEmpty, "\(warnings(fleet))")
    }

    @Test func only660sAnswerThePowerCheck() {
        let (fleet, clock) = rig()
        run(fleet, clock, 3)
        for l in fleet.lights {
            #expect((l.reportedOn != nil) == (l.model == .rgb660Pro), "\(l.name)")
        }
        let cb = fleet.lights.first { $0.model == .cb120b }!
        run(fleet, clock, 1)
        for b in [10, 20, 30] {
            fleet.set(cb, to: .white(b, 4000))
            run(fleet, clock, 3)
        }
        #expect(cb.log.entries.contains { $0.text.hasPrefix("Doesn't answer the power check") })
    }

    @Test func aDroppedLinkKeepsTheSettingAndComesBack() {
        let (fleet, clock) = rig()
        run(fleet, clock, 3)
        let l = fleet.lights[0]
        let day = l.state
        fleet.mockLights?.dropLink(l.id)
        #expect(l.state == day && l.delivered == nil && !l.controllable)
        run(fleet, clock, MockLights.reconnectAfter + 3)
        #expect(l.controllable && l.delivered == day && l.mockShows == day)
        #expect(warnings(fleet).isEmpty, "\(warnings(fleet))")
    }

    @Test func aLightThatLostPowerIsSetAgain() {
        let (fleet, clock) = rig()
        run(fleet, clock, 3)
        for l in [fleet.lights[0], fleet.lights[7]] {
            let day = l.state
            fleet.mockLights?.dropLink(l.id, powerCut: true)
            // Back at its own setting, which isn't ours.
            #expect(l.mockShows != day)
            // A scene chosen while it is away is where it comes back to.
            let night = fleet.scenes[1]
            fleet.apply(night)
            run(fleet, clock, max(night.fade, MockLights.reconnectAfter) + 3)
            #expect(l.mockShows == night.lights[l.id], "\(l.name)")
            #expect(fleet.activeScene?.name == "Night")
            var start = fleet.scenes[0]
            start.fade = 0
            fleet.apply(start)
            run(fleet, clock, 3)
        }
        #expect(warnings(fleet).isEmpty, "\(warnings(fleet))")
    }

    @Test func mockLightsAreNotSaved() {
        let (fleet, clock) = rig()
        run(fleet, clock, 3)
        #expect(fleet.lights.allSatisfy { $0.state != nil })
        #expect(fleet.lightSettings.isEmpty)
    }

    @Test func allOffThenOnRestores() {
        let (fleet, clock) = rig()
        run(fleet, clock, 3)
        let before = fleet.lights.map(\.state)
        fleet.allLightsOff()
        run(fleet, clock, 3)
        #expect(fleet.lights.allSatisfy { $0.mockShows?.on == false })
        fleet.allLightsOn()
        run(fleet, clock, 3)
        #expect(fleet.lights.map(\.state) == before)
        #expect(fleet.activeScene?.name == "Day")
    }

    @Test func editingOneLightInAScene() {
        let (fleet, _) = rig()
        let day = fleet.scenes[0]
        let l = fleet.lights[0]
        fleet.set(l, to: LightState(on: true, brightness: 30, colour: .effect(.candle)))
        fleet.takeLight(l, into: day.id)
        #expect(fleet.scene(day.id)?.lights[l.id]?.colour == .effect(.candle))
        fleet.leaveOut(l, of: day.id)
        #expect(fleet.scene(day.id)?.lights[l.id] == nil)
        #expect(fleet.activeScene?.id == day.id)
    }

    @Test func colourIsRefusedForACB120B() {
        let (fleet, _) = rig()
        let cb = fleet.lights.first { $0.model == .cb120b }!
        let before = cb.state
        fleet.set(cb, to: LightState(on: true, brightness: 50, colour: .colour(hue: 120, saturation: 100)))
        #expect(cb.state == before)
        #expect(cb.log.entries.last?.level == .warning)
    }
}

@Suite struct SignalGraphs {
    @Test func aReadingIsHeldUntilTheNext() {
        let h = SignalHistory()
        h.add(-40, at: 100)
        h.add(-20, at: 101.2)
        h.add(-50, at: 104)
        #expect(h.runs(now: 105) == [[.init(from: 100, to: 101.2, db: -40), .init(from: 101.2, to: 104, db: -20), .init(from: 104, to: 105, db: -50)]])
    }

    /// Held only as long as a status is fresh: then the line stops, and starts again with the next reading.
    @Test func silenceBreaksTheLine() {
        let h = SignalHistory()
        h.add(-40, at: 100)
        h.add(-30, at: 200)
        let hold = Health.staleAfter
        #expect(h.runs(now: 300) == [[.init(from: 100, to: 100 + hold, db: -40)], [.init(from: 200, to: 200 + hold, db: -30)]])
        #expect(h.runs(now: 300, bin: 10) == [[.init(from: 100, to: 100 + hold, db: -40)], [.init(from: 200, to: 200 + hold, db: -30)]])
    }

    /// The part on screen (older than `lag`) is the same before and after a new reading.
    @Test func aNewReadingNeverRedrawsWhatIsOnScreen() {
        for bin in [2.0, 5, 10] {
            let h = SignalHistory()
            func onScreen(_ edge: Double) -> [SignalHistory.Step] {
                h.runs(now: edge + SignalHistory.lag(bin: bin), bin: bin).flatMap { $0 }.filter { $0.from <= edge }
                    .map { .init(from: $0.from, to: min($0.to, edge), db: $0.db) }
            }
            for i in 0..<60 {
                let t = 100 + Double(i) * 1.3
                let edge = t - SignalHistory.lag(bin: bin)
                let before = onScreen(edge)
                h.add(Float(-50 + (i * 7) % 40), at: t)
                if i > 0 { #expect(onScreen(edge) == before) }
            }
        }
    }

    /// Starts zoomed in, widens with the readings, stops at an hour.
    @Test func theGraphWidensToAnHour() {
        let h = SignalHistory()
        #expect(h.shown(now: 100) == 60)
        h.add(-40, at: 100)
        #expect(h.shown(now: 130) == 60)
        #expect(h.shown(now: 700) == 600)
        #expect(h.shown(now: 9000) == 3600)
        #expect(h.shown(now: 9000, most: SignalHistory.cardSpan) == 300)
        #expect(SignalHistory.bin(for: 60) == 2 && SignalHistory.bin(for: 1800) == 5 && SignalHistory.bin(for: 3600) == 10)
    }

    @Test func aBinShowsItsLoudestReading() {
        let h = SignalHistory()
        for (i, db) in [Float(-50), -12, -48, -47, -46].enumerated() { h.add(db, at: 100 + Double(i) * 4) }
        #expect(h.runs(now: 117, bin: 10) == [[.init(from: 100, to: 110, db: -12), .init(from: 110, to: 117, db: -46)]])
    }

    @Test func anHourIsKept() {
        let h = SignalHistory()
        for i in 0..<8000 { h.add(-30, at: Double(i)) }
        #expect(h.readings.count >= 3600 && h.readings.count <= 3722)
        #expect(h.runs(now: 7999)[0][0].from == 7999 - SignalHistory.span)
    }
}

@Suite struct ReportLines {
    private func line(_ o: RecorderObservation, now: Double, link: LinkPhase = .relayed) -> ReportLine {
        ReportLine(Health.assess(o, now: now), link: link)
    }

    @Test func whatTheCardSays() {
        var s = RecorderStatus()
        s.state = .stopped
        var o = RecorderObservation(statusAt: 100, status: s)
        #expect(line(o, now: 102).text == "Normal operation · reported 2 s ago")
        #expect(line(o, now: 102).severity == .ok)
        // Not normal once stale, whatever else is wrong.
        #expect(line(o, now: 117).text == "No report for 17 s" && line(o, now: 117).severity == .warning)
        #expect(line(o, now: 140).text == "No report for 40 s")
        o.lastCheck = AudioCheck(at: 90, signal: false)
        o.batteryBars = 1
        #expect(line(o, now: 100) == line(o, now: 101))
        #expect(line(o, now: 100).text == "No signal at last audio check · reported just now")
        #expect(line(o, now: 100).others == ["Battery low"])
        #expect(line(RecorderObservation(), now: 100, link: .notSeen).text == "Not seen · no report yet")
        // Says REC with no card time left: never "normal".
        s.state = .recording
        s.remaining = 0
        #expect(line(RecorderObservation(statusAt: 100, status: s), now: 100).text == "Recording not verified · reported just now")
    }

    /// A calmer card must not let a sync through to a unit that may have started rolling.
    @Test func syncStillWantsFreshStatus() {
        let f = Fleet(library: Library(network: NetworkID(hex: "5ADB74"), devices: [DeviceRecord(kind: .recorder, mac: "A4C138D00001", node: 1, name: "MIC 1")]),
                      libraryURL: nil, logDirectory: nil, clock: { 100 })
        f.recorders[0].apply(status: RecorderStatus(), at: 93)
        #expect(f.timecodeChecks().unknown == ["MIC 1"])
        #expect(!f.recorders[0].health(now: 100).isStale)
    }
}

@Suite struct AudioChecks {
    /// A card swaps its graph for the live check: it must be told when the stream moves.
    @Test func cardsHearWhenACheckStarts() {
        let r = DeviceRecord(kind: .recorder, mac: "A4C138D00001", node: 1, name: "MIC 1")
        let f = Fleet(library: Library(network: NetworkID(hex: "5ADB74"), devices: [r]), libraryURL: nil, logDirectory: nil, clock: { 0 })
        nonisolated(unsafe) var told = false
        withObservationTracking { _ = f.streamUse(f.recorders[0]) } onChange: { told = true }
        f.audioMac = r.mac
        #expect(told && f.streamUse(f.recorders[0]) == .check)
    }

    private final class Audio: Transport {
        var picks: [String?] = []
        var solo: [String?] = []
        var syncs: [String] = []
        func setSolo(_ mac: String?) { solo.append(mac) }
        var prepared: [String] = []
        func prepareLink(_ mac: String) { prepared.append(mac) }
        var commands: [Command] = []
        func send(_ command: Command) {
            commands.append(command)
            if command.key == "sync" { syncs.append(command.through!) }
        }
        var timeSets: [String] { commands.filter { $0.key == "timecode" }.map { $0.targets[0].mac } }
        /// Every unit acknowledges the last sync.
        func acknowledge() { if let c = commands.last { for t in c.targets { c.done(t.mac, .confirmed) } } }
        func setAudio(_ mac: String?) { picks.append(mac) }
    }

    private static let first = Fleet.firstCheckAfter

    /// The sync waits until its source is the only unit linked, checks again that
    /// nothing is rolling, and puts the mesh back after.
    @Test func aMeshSyncGoesOutThroughItsSourceAlone() {
        let mic = "AAAAAAAAAAA1"
        for started in [false, true] {
            nonisolated(unsafe) var t = 0.0
            let devices = (1...3).map { (n: Int) in DeviceRecord(kind: .recorder, mac: "AAAAAAAAAAA\(n)", node: n, name: "MIC \(n)") }
            let f = Fleet(library: Library(network: NetworkID(bytes: [0x5A, 0xDB, 0x74]), devices: devices), libraryURL: nil, logDirectory: nil, clock: { t })
            let radio = Audio()
            f.transport = radio
            for d in devices { f.linkChanged(d.mac, .relayed, note: nil) }
            func fresh(_ state: RecordState = .stopped) {
                var s = RecorderStatus()
                s.state = state
                for r in f.recorders { r.status = s; r.statusAt = t }
            }
            fresh()
            f.syncAll(to: mic)
            f.advanceSync()
            #expect(radio.solo == [mic] && radio.syncs.isEmpty && !f.canSync(through: mic))
            t = 10
            f.soloReady(mic)
            // The recorders were last heard 10 s ago: not good enough.
            f.advanceSync()
            #expect(radio.syncs.isEmpty)
            fresh(started ? .recording : .stopped)
            f.advanceSync()
            #expect(radio.syncs == (started ? [] : [mic]))
            // The mesh is back as soon as the command is out, before the result is checked.
            t = 20
            radio.acknowledge()
            f.advanceSync()
            #expect(radio.solo == [mic, nil] && f.syncing == !started)
            t = 75
            f.advanceSync()
            #expect(radio.solo == [mic, nil] && !f.syncing)
        }
    }

    /// The sync buttons went grey and stayed grey (owner, 29 Dec 2026): nothing told the menu that
    /// the check had finished. It also ends as soon as every unit has been read enough.
    @Test func aSyncIsCheckedEarlyAndTheButtonsComeBack() throws {
        let rate = try #require(FrameRate(index: 1, extended: 0))
        nonisolated(unsafe) var t = 0.0
        let devices = (1...2).map { (n: Int) in DeviceRecord(kind: .recorder, mac: "AAAAAAAAAAA\(n)", node: n, name: "MIC \(n)") }
        let f = Fleet(library: Library(network: NetworkID(bytes: [0x5A, 0xDB, 0x74]), devices: devices), libraryURL: nil, logDirectory: nil, clock: { t })
        let radio = Audio()
        f.transport = radio
        for d in devices { f.linkChanged(d.mac, .relayed, note: nil) }
        func read() throws {
            for r in f.recorders {
                var s = TimecodeStatus(tcLive: [1] + Array(repeating: 0, count: 15))
                s.timecode = Timecode().adding(seconds: 1000 + t, rate: rate)
                r.timecodeStatus = s
                var status = RecorderStatus()
                status.state = .stopped
                status.timecode = s.timecode
                r.apply(status: status, at: t)
            }
        }
        try read()
        #expect(f.recorders[0].frameRate == rate)
        f.syncAll(to: devices[0].mac)
        #expect(f.timecodeProgress() == "Sync All to MIC 1: connecting")
        f.soloReady(devices[0].mac)
        f.advanceSync()
        #expect(f.timecodeProgress() == "Sync All to MIC 1: sending")
        nonisolated(unsafe) var told = false
        withObservationTracking { _ = f.canSync(through: devices[1].mac) } onChange: { told = true }
        while f.syncing, t < 100 {
            t += 1
            try read()
            if t == 5 { radio.acknowledge() }
            f.advanceSync()
            // Six seconds in it is done, and another can be sent, though it is still being checked.
            if t == 6 {
                #expect(f.syncing && f.timecodeProgress() == nil && f.canSync(through: devices[1].mac))
                #expect(f.outcome?.ok == true && f.outcome?.text == "Sync All to MIC 1 sent")
            }
        }
        #expect(t > 25 && t < 35)
        #expect(told && f.canSync(through: devices[1].mac))
        #expect(f.outcome?.ok == true && f.outcome?.text == "Every unit is in sync with MIC 1")
        // Asking the question starts the link.
        f.confirming = .syncTo(devices[1].mac)
        #expect(radio.prepared == [devices[1].mac])
    }

    /// Matched is judged against the unit the owner chose, and nothing is matched until one is.
    @Test func timecodeIsMatchedAgainstTheChosenReference() throws {
        let rate = try #require(FrameRate(index: 1, extended: 0))
        nonisolated(unsafe) var t = 0.0
        let devices = (1...2).map { (n: Int) in DeviceRecord(kind: .recorder, mac: "AAAAAAAAAAA\(n)", node: n, name: "MIC \(n)") }
            + [DeviceRecord(kind: .timecode, mac: "10A562513815", node: 15, name: "ATEM")]
        let f = Fleet(library: Library(network: NetworkID(bytes: [0x5A, 0xDB, 0x74]), devices: devices), libraryURL: nil, logDirectory: nil, clock: { t })
        func read(mic2: Double) {
            var s = TimecodeStatus(tcLive: [1] + Array(repeating: 0, count: 15))
            for (r, off) in zip(f.recorders, [0, mic2]) {
                r.timecodeStatus = s
                var status = RecorderStatus()
                status.timecode = Timecode().adding(seconds: 1000 + t + off, rate: rate)
                r.apply(status: status, at: t)
            }
            s.timecode = Timecode().adding(seconds: 1000 + t, rate: rate)
            f.timecodes[0].apply(status: s, at: t)
        }
        func matched() -> [Bool] { devices.map { f.sync($0.mac)?.withinTolerance ?? false } }
        for i in 0..<25 { t = Double(i); read(mic2: 5) }
        #expect(matched() == [false, false, false])
        f.setTimecodeReference("10A562513815")
        #expect(matched() == [true, false, true])
        #expect(devices.map { timecodeColor(f.sync($0.mac)) } == [Theme.good, Theme.error, Theme.good])
        #expect(timecodeColor(nil) == Theme.text)
        f.setTimecodeReference(devices[1].mac)
        #expect(matched() == [false, true, false])
        // The recorders go quiet: a match can't be claimed from old readings.
        f.setTimecodeReference("10A562513815")
        t += Health.staleAfter + 1
        #expect(matched() == [false, false, true])
        f.remove("10A562513815")
        #expect(f.library.timecodeReference == nil)
        let saved = try JSONEncoder().encode(Library(network: nil, devices: [], timecodeReference: "A"))
        #expect(try JSONDecoder().decode(Library.self, from: saved).timecodeReference == "A")
    }

    /// Colours come with the first reading and move with a command (owner, 29 Dec 2026), and the
    /// readings have the last word.
    @Test func timecodeColoursDontWaitForReadings() throws {
        let rate = try #require(FrameRate(index: 1, extended: 0))
        nonisolated(unsafe) var t = 0.0
        let devices = (1...2).map { (n: Int) in DeviceRecord(kind: .recorder, mac: "AAAAAAAAAAA\(n)", node: n, name: "MIC \(n)") }
        let a = devices[0].mac, b = devices[1].mac
        let f = Fleet(library: Library(network: NetworkID(bytes: [0x5A, 0xDB, 0x74]), devices: devices, timecodeReference: a), libraryURL: nil, logDirectory: nil, clock: { t })
        let radio = Audio()
        f.transport = radio
        for d in devices { f.linkChanged(d.mac, .polling, note: nil) }
        /// Seconds ahead of the clock each unit really is.
        var real = [1000.0, 1300.0]
        func read() {
            for (r, off) in zip(f.recorders, real) {
                r.timecodeStatus = TimecodeStatus(tcLive: [1] + Array(repeating: 0, count: 15))
                var s = RecorderStatus()
                s.timecode = Timecode().adding(seconds: t + off, rate: rate)
                r.apply(status: s, at: t)
            }
        }
        func matched() -> Bool? { f.sync(b)?.withinTolerance }
        #expect(matched() == nil)
        read()
        #expect(matched() == false)
        // The sync goes out: matched at once, though readings from before it still arrive.
        f.syncAll(to: a)
        f.soloReady(a)
        f.advanceSync()
        radio.acknowledge()
        #expect(radio.syncs == [a] && matched() == true)
        #expect(f.recorders[1].timecodeRoll.timecode(now: t, rate: rate) == f.recorders[0].timecodeRoll.timecode(now: t, rate: rate))
        t = 1
        read()
        #expect(matched() == true)
        // It didn't take on MIC 2: two readings after it should have, and it says so.
        t = 7
        f.advanceSync()
        t = 10; read()
        t = 11; read()
        #expect(matched() == false)
        // One stray reading changes nothing; a real change shows on the second.
        real = [1000, 1000]
        t = 12; read()
        t = 13; read()
        #expect(matched() == true)
        for i in 14..<50 { t = Double(i); read() }
        #expect(f.sync(b)?.tolerance == syncTolerance)
        real[1] = 990
        t = 50; read()
        #expect(matched() == true)
        t = 51; read()
        #expect(matched() == false)
        // Setting one unit's timecode shows at once too.
        f.setTimecode(b, to: .from(Timecode().adding(seconds: t + 1000, rate: rate), Date()))
        #expect(radio.timeSets == [b] && matched() == true)
        // Either side of midnight is still in step.
        #expect(abs(rate.shortest(86_399.9)) < 0.11)
    }

    /// Time of day goes to the one unit asked for (owner, 29 Dec 2026), and is read back.
    @Test func timeOfDayIsSetOnOneUnitAndReadBack() throws {
        let t = 0.0
        let devices = (1...2).map { (n: Int) in DeviceRecord(kind: .recorder, mac: "AAAAAAAAAAA\(n)", node: n, name: "MIC \(n)") }
        let f = Fleet(library: Library(network: NetworkID(bytes: [0x5A, 0xDB, 0x74]), devices: devices), libraryURL: nil, logDirectory: nil, clock: { t })
        let radio = Audio()
        f.transport = radio
        let mic = devices[0].mac, r = f.recorders[0]
        for d in devices { f.linkChanged(d.mac, .relayed, note: nil) }
        func read(_ tc: Timecode, _ state: RecordState = .stopped) {
            var s = RecorderStatus()
            s.state = state
            s.timecode = tc
            r.apply(status: s, at: t)
        }
        r.timecodeStatus = TimecodeStatus(tcLive: [1] + Array(repeating: 0, count: 15))
        // Never on a recorder that is rolling.
        read(Timecode(), .recording)
        f.setTimecode(mic, to: .timeOfDay)
        #expect(radio.timeSets.isEmpty)
        read(Timecode())
        f.setTimecode(mic, to: .timeOfDay)
        #expect(radio.timeSets == [mic] && radio.syncs.isEmpty)
        // Never read back.
        radio.commands[0].done(mic, .unconfirmed(acked: true))
        #expect(f.timecodeSets.isEmpty && f.outcome?.ok == false)
        f.setTimecode(mic, to: .timeOfDay)
        radio.commands[1].done(mic, .confirmed)
        #expect(f.timecodeSets.isEmpty && f.outcome?.ok == true)
    }

    @Test func aRelayedMicIsCheckedOnceItsLinkIsUp() {
        let (f, t) = fleet(1)
        let mic = "AAAAAAAAAAA1"
        f.linkChanged(mic, .relayed, note: nil)
        run(f, from: 0, to: Self.first)
        #expect(t.picks == [mic])
        // The link is still coming up: the turn's clock hasn't started, and the check isn't dropped.
        f.linkChanged(mic, .connecting(attempt: 1), note: nil)
        run(f, from: Self.first + 0.5, to: Self.first + Fleet.linkWait - 1)
        #expect(t.picks == [mic])
        // Linked and streaming at last, and no audio arrives: two looks from then.
        let up = Self.first + Fleet.linkWait - 0.5
        f.linkChanged(mic, .streaming, note: nil)
        run(f, from: up, to: up + 2 * Fleet.audioTurn - 1)
        #expect(t.picks == [mic])
        run(f, from: up + 2 * Fleet.audioTurn - 0.5, to: up + 2 * Fleet.audioTurn + 1)
        #expect(t.picks == [mic, nil])
        #expect(f.recorder(mic)!.lastCheck?.arrived == false)
        #expect(f.recorder(mic)!.checks.checks.map(\.result) == ["no audio arrived"])
    }

    @Test func aCheckWhoseLinkNeverComesUpIsNotAFailure() {
        let (f, t) = fleet(1)
        let mic = "AAAAAAAAAAA1"
        f.linkChanged(mic, .relayed, note: nil)
        run(f, from: 0, to: Self.first)
        f.linkChanged(mic, .connecting(attempt: 1), note: nil)
        run(f, from: Self.first + 0.5, to: Self.first + Fleet.linkWait + 1)
        // Given up after `linkWait`: nothing learned about its audio, so no result and no warning.
        #expect(t.picks == [mic, nil])
        #expect(f.recorder(mic)!.lastCheck == nil && f.recorder(mic)!.checks.checks.isEmpty)
        #expect(f.recorder(mic)!.health(now: Self.first + Fleet.linkWait + 1).warnings.isEmpty)
        // Tried again a minute later, not at once.
        f.linkChanged(mic, .relayed, note: nil)
        run(f, from: Self.first + Fleet.linkWait + 1.5, to: Self.first + Fleet.linkWait + 55)
        #expect(t.picks.count == 2)
        run(f, from: Self.first + Fleet.linkWait + 55.5, to: Self.first + Fleet.linkWait + 62)
        #expect(t.picks.last == mic)
    }

    @Test func aRepeatedReplyIsNotANewReading() {
        let devices = [DeviceRecord(kind: .recorder, mac: "A4C138D00C74", node: 4, name: "MIC 10")]
        let f = Fleet(library: Library(network: NetworkID(bytes: [0x5A, 0xDB, 0x74]), devices: devices), libraryURL: nil, logDirectory: nil, clock: { 0 })
        let reply = [UInt8](hex: "B51E5ADB7404D00C744CFFFFC4F43A0000000E84CAF3002A11000000 12A6")!
        f.ingest(link: "0C74", reply, at: 10)
        #expect(f.recorders[0].statusAt == 10)
        // The same bytes again by another link or late through the mesh: still the reading from 10.
        f.ingest(link: "0C74", reply, at: 10.4)
        #expect(f.recorders[0].statusAt == 10)
        // After a second, identical bytes are a new read of a unit whose timecode isn't running.
        f.ingest(link: "0C74", reply, at: 11.2)
        #expect(f.recorders[0].statusAt == 11.2)
    }

    private func fleet(_ count: Int = 3) -> (Fleet, Audio) {
        let devices = (1...count).map { (n: Int) in DeviceRecord(kind: .recorder, mac: "AAAAAAAAAAA\(n)", node: n, name: "MIC \(n)") }
        let f = Fleet(library: Library(network: NetworkID(bytes: [0x5A, 0xDB, 0x74]), devices: devices), libraryURL: nil, logDirectory: nil, clock: { 0 })
        let t = Audio()
        f.transport = t
        for d in devices { f.linkChanged(d.mac, .polling, note: nil) }
        return (f, t)
    }

    /// Runs the fleet's audio decisions from `from` to `to`, with fresh status on every recorder
    /// and sound on the meter of all but `quiet`.
    private func run(_ f: Fleet, from: Double, to: Double, quiet: Set<String> = [], stale: Set<String> = []) {
        var t = from
        while t <= to {
            for r in f.recorders {
                if !stale.contains(r.id) { r.statusAt = t }
                if !quiet.contains(r.id) { r.soundAt = t }
            }
            f.rotateAudio(at: t)
            // A linked recorder given the stream streams; the others don't.
            for r in f.recorders where r.link == .polling || r.link == .streaming { r.link = r.id == f.audioMac ? .streaming : .polling }
            t += 0.5
        }
    }

    /// Checks go round every microphone in order, one a minute, whatever the meters say.
    @Test func checksGoRoundEveryMicrophone() {
        let (f, t) = fleet()
        run(f, from: 0, to: Self.first + 3 * Fleet.checkEvery + 1)
        #expect(t.picks == ["AAAAAAAAAAA1", nil, "AAAAAAAAAAA2", nil, "AAAAAAAAAAA3", nil, "AAAAAAAAAAA1"])
    }

    @Test func aHungMicrophoneIsPassedOver() {
        let (f, t) = fleet()
        let hung = "AAAAAAAAAAA2"
        run(f, from: 0, to: 0)
        run(f, from: 0.5, to: Self.first + 2 * Fleet.checkEvery + 1, stale: [hung])
        #expect(t.picks.compactMap { $0 } == ["AAAAAAAAAAA1", "AAAAAAAAAAA3", "AAAAAAAAAAA1"])
    }

    @Test func aFailedCheckComesRoundSooner() {
        let (f, t) = fleet(9)
        // No audio ever arrives: the first microphone's check fails, and it is looked at again
        // after `recheckFailed`, before the round is over.
        run(f, from: 0, to: Self.first + Fleet.recheckFailed + 1)
        #expect(t.picks.compactMap { $0 }.last == "AAAAAAAAAAA1")
        #expect(t.picks.compactMap { $0 }.count == 6)
    }

    @Test func anOpenPageHasTheStreamAndNoCheckIsSaved() {
        let (f, t) = fleet()
        // Opened in the middle of its own check: the stream becomes the page's.
        run(f, from: 0, to: Self.first + 2)
        #expect(f.streamUse(f.recorders[0]) == .check)
        f.openPage("AAAAAAAAAAA1")
        run(f, from: Self.first + 2.5, to: 200)
        #expect(t.picks == ["AAAAAAAAAAA1"])
        #expect(f.streamUse(f.recorders[0]) == .page)
        // Another page: the stream follows, and closing the first one late changes nothing.
        f.openPage("AAAAAAAAAAA3")
        f.closePage("AAAAAAAAAAA1")
        run(f, from: 200.5, to: 210)
        #expect(t.picks.last == "AAAAAAAAAAA3")
        f.closePage("AAAAAAAAAAA3")
        run(f, from: 210.5, to: 211)
        #expect(t.picks.last == .some(nil))
        #expect(f.recorders.allSatisfy { $0.checks.checks.isEmpty })
    }

    /// A check with sound ends after `checkLength` of it and keeps it: the last 10, newest first,
    /// on disk with their WAVs.
    @Test func checksAreKeptAsWaveformAndSound() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "checks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = CheckArchive(directory: dir)
        let tone = (0..<96_000).map { sin(Float($0) * 0.1) * 0.5 }
        for i in 0..<12 {
            try archive.add(samples: tone, date: Date(timeIntervalSince1970: 1_800_000_000 + Double(i) * 60), signal: true, arrived: true, loudest: -9)
        }
        try archive.add(samples: [], date: Date(timeIntervalSince1970: 1_800_001_000), signal: false, arrived: false, loudest: -120)
        let again = CheckArchive(directory: dir)
        #expect(again.checks == archive.checks && again.problem == nil)
        #expect(again.checks.count == CheckArchive.keep)
        #expect(again.checks[0].file == nil && again.checks[0].result == "no audio arrived")
        #expect(again.checks[1].seconds == 6 && again.checks[1].high.count == SavedCheck.slices)
        #expect(abs(again.checks[1].high.max()! - 0.5) < 0.01)
        let wavs = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".wav") }
        #expect(wavs.count == 9 && Set(wavs) == Set(again.checks.compactMap(\.file)))
        let sound = try AVAudioFile(forReading: #require(again.url(again.checks[1])))
        #expect(sound.length == 96_000 && sound.fileFormat.sampleRate == 16_000)
    }

    /// Opening a microphone's page keeps the sound its stream brought, in the same history.
    @Test func anOpenedPagesStreamIsKept() {
        let (f, _) = fleet()
        let mic = f.recorders[0]
        func stream(_ blocks: Int, from t: Double) {
            for i in 0..<blocks {
                mic.apply(audioSeq: UInt16(i), levels: BlockLevels([Int16](repeating: 8000, count: 320)), at: t + Double(i) * 0.02)
            }
        }
        f.openPage(mic.id)
        run(f, from: 0, to: 1)
        stream(1000, from: 1)
        f.closePage(mic.id)
        run(f, from: 21.5, to: 21.5)
        #expect(mic.checks.checks.count == 1)
        #expect(mic.checks.checks.first?.live == true && mic.checks.checks.first?.seconds == 20)

        // Opened and left before any audio: nothing to keep.
        f.openPage(mic.id)
        run(f, from: 22, to: 22)
        f.closePage(mic.id)
        run(f, from: 22.5, to: 22.5)
        #expect(mic.checks.checks.count == 1)

        // Quitting with the page open keeps it too, once.
        f.openPage(mic.id)
        run(f, from: 23, to: 23)
        stream(500, from: 23)
        f.keepLiveAudio()
        f.closePage(mic.id)
        run(f, from: 33.5, to: 33.5)
        #expect(mic.checks.checks.map(\.seconds) == [10, 20])
    }

    @Test func aDamagedCheckListIsReportedAndLeftAlone() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "checks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let index = dir.appending(path: "checks.json")
        try Data("not json".utf8).write(to: index)
        let archive = CheckArchive(directory: dir)
        #expect(archive.problem != nil)
        try archive.add(samples: [0.1], date: .now, signal: true, arrived: true, loudest: -20)
        #expect(try String(contentsOf: index, encoding: .utf8) == "not json")
    }

    @Test func listenKeepsTheStream() {
        let (f, t) = fleet()
        f.listening = "AAAAAAAAAAA3"
        run(f, from: 0, to: 100)
        #expect(t.picks == ["AAAAAAAAAAA3"])
        f.listening = nil
        run(f, from: 100.5, to: 101)
        #expect(t.picks.last == .some(nil))
    }

    @Test func aCheckThatStopsTheOthersStatusIsAbandoned() {
        let (f, t) = fleet(6)
        let mic = "AAAAAAAAAAA1"
        let others = Set(f.recorders.map(\.id)).subtracting([mic])
        run(f, from: 0, to: Self.first)
        #expect(t.picks == [mic])
        // Every other recorder goes silent while it streams.
        run(f, from: Self.first + 0.5, to: Self.first + Health.sureFor + 1, stale: others)
        #expect(t.picks == [mic, nil])
        #expect(f.recorder(mic)!.lastCheck == nil)
        // And it rests before the next.
        run(f, from: Self.first + Health.sureFor + 1.5, to: Self.first + Fleet.checkEvery - 1)
        #expect(t.picks.count == 2)
    }

    @Test func oneQuietMomentIsNotReported() {
        var s = RecorderStatus()
        s.state = .stopped
        // Has the stream, quiet for 5 s: not yet. Quiet for two turns: reported.
        var o = RecorderObservation(statusAt: 100, status: s, audioExpected: true, audioAskedAt: 90, audioAt: 100, quietSince: 95)
        #expect(Health.assess(o, now: 100).warnings.isEmpty)
        o.quietSince = 100 - Health.audioProblemAfter
        #expect(Health.assess(o, now: 100).warnings == ["No signal"])
        // Slow to start: nothing for 5 s is not a fault either.
        o = RecorderObservation(statusAt: 100, status: s, audioExpected: true, audioAskedAt: 95)
        #expect(Health.assess(o, now: 100).warnings.isEmpty)
        #expect(Health.assess(o, now: 95 + Health.audioProblemAfter).warnings.contains("No monitor audio"))
    }

    @Test func failedCheckWarnsUntilTheMeterMoves() {
        var s = RecorderStatus()
        s.state = .stopped
        var o = RecorderObservation(statusAt: 100, status: s)
        o.lastCheck = AudioCheck(at: 90, signal: false)
        o.soundAt = 80
        #expect(Health.assess(o, now: 100).warnings == ["No signal"])
        // The warning reads the same when the stream comes back round, so it doesn't flicker.
        o.audioExpected = true
        o.audioAskedAt = 99
        #expect(Health.assess(o, now: 100).warnings == ["No signal"])
        o.soundAt = 95
        #expect(Health.assess(o, now: 100).warnings.isEmpty)
        o.lastCheck = AudioCheck(at: 90, signal: false, arrived: false)
        #expect(Health.assess(o, now: 100).warnings == ["No monitor audio"])
    }

    @Test func syncOffsetCoversThirtySecondsAtAnyRate() {
        var tc = OffsetTracker()
        let rate = FrameRate(index: 1, extended: 0)!
        // Timecode `seconds` in, at 24 fps (whole frames only).
        func at(_ seconds: Double) -> Timecode { Timecode(frameCount: Int((seconds * 24).rounded()), rate: rate) }
        // The least-delayed sample is 20 s back; at 4 a second it must still count.
        tc.add(at(1000), at: 0)
        for i in 1...80 { tc.add(at(1000 + Double(i) * 0.25 - 2.0 / 24), at: Double(i) * 0.25) }
        #expect(tc.offset(rate) == 1000)
        #expect(tc.offset(nil) == nil)
        for i in 81...140 { tc.add(at(1000 + Double(i) * 0.25 - 2.0 / 24), at: Double(i) * 0.25) }
        #expect(abs(tc.offset(rate)! - (1000 - 2.0 / 24)) < 1e-9)
    }

    /// The playhead follows the sound, and goes when it stops.
    @Test func thePlayheadFollowsTheSound() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "playhead-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_000)!
            silence.frameLength = 32_000
            try file.write(from: silence)
        }
        let player = CheckPlayer(), id = UUID()
        player.toggle(id, url)
        try #require(player.playing == id)
        try await Task.sleep(for: .seconds(1))
        #expect(player.progress > 0.2 && player.progress < 0.8)
        player.toggle(id, url)
        #expect(player.playing == nil && player.progress == 0)
    }

    /// Acknowledging from the card (owner, 29 Dec 2026).
    @Test func acknowledgedWarningsStayQuietUntilTheyComeBack() {
        let r = Recorder(DeviceRecord(kind: .recorder, mac: "AAAAAAAAAAA1", node: 1, name: "MIC 1"), logDirectory: nil)
        var s = RecorderStatus()
        s.state = .stopped
        s.remaining = 3600
        s.peakL = 60
        s.peakR = 60
        func at(_ t: Double) -> Health {
            r.apply(status: s, at: t)
            let h = r.health(now: t)
            r.noteHealth(h, at: t)
            return h
        }
        r.setBattery(1)
        r.raise("Gain changed on the unit")
        #expect(at(0).severity == .alarm)
        #expect(r.clearable == ["Gain changed on the unit", "Battery low"])
        r.acknowledge(now: 0)
        var h = at(1)
        #expect(h.severity == .ok && h.warnings.isEmpty && r.clearable.isEmpty)
        #expect(ReportLine(h, link: .relayed).text == "Battery low (acknowledged) · reported just now")
        // Not logged as over: it is still true.
        #expect(!r.log.entries.contains { $0.text == "Cleared: Battery low" })
        // Gone for a moment: still acknowledged. Gone for longer: warns when it comes back.
        r.setBattery(3); _ = at(2)
        r.setBattery(1); #expect(at(10).severity == .ok)
        r.setBattery(3); _ = at(45)
        r.setBattery(1); #expect(at(46).severity == .warning)
        // A dead microphone, acknowledged before a take, is an alarm again in it.
        r.setBattery(4)
        r.acknowledged["No signal"] = 46
        r.pending = PendingRecord(recording: true)
        s.state = .recording
        _ = at(47)
        #expect(r.acknowledged["No signal"] == nil)
        // A recording that can't be verified can't be waved away.
        s.remaining = 0
        h = at(48)
        #expect(h.severity == .alarm && h.clearable.isEmpty, "\(h)")
        r.acknowledge(now: 48)
        #expect(at(49).severity == .alarm)
    }

    @Test func clippingShowsAndHoldsSteady() {
        let r = Recorder(DeviceRecord(kind: .recorder, mac: "AAAAAAAAAAA1", node: 1, name: "MIC 1"), logDirectory: nil)
        var s = RecorderStatus()
        s.state = .recording
        s.peakL = 12
        s.peakR = 12
        r.apply(status: s, at: 0)
        #expect(!r.health(now: 0).warnings.contains { $0.hasPrefix("Clipping") })
        // One reading at full scale: the warning holds for `clipShownFor`, then clears.
        s.peakL = 0
        s.peakR = 0
        r.apply(status: s, at: 1)
        s.peakL = 20
        s.peakR = 20
        r.apply(status: s, at: 1.3)
        #expect(r.health(now: 1.3).warnings.contains { $0.hasPrefix("Clipping") })
        r.apply(status: s, at: Health.clipShownFor)
        #expect(r.health(now: Health.clipShownFor).warnings.contains { $0.hasPrefix("Clipping") })
        r.apply(status: s, at: Health.clipShownFor + 1.5)
        #expect(!r.health(now: Health.clipShownFor + 1.5).warnings.contains { $0.hasPrefix("Clipping") })
    }

    /// Boxes are read once a minute (owner, 29 Dec 2026): often only until their timecode is
    /// measured, and again if it moves.
    @Test func aBoxIsReadOftenOnlyWhileItsTimecodeIsMeasured() throws {
        let box = TimecodeBox(DeviceRecord(kind: .timecode, mac: "10A562513815", node: 15, name: "ATEM"), logDirectory: nil)
        var asked = 0
        box.onMeasuring = { asked += 1 }
        let rate = try #require(FrameRate(index: 1, extended: 0))
        func read(_ seconds: Double, at t: Double) {
            var s = TimecodeStatus(tcLive: [1] + Array(repeating: 0, count: 15))
            s.timecode = Timecode().adding(seconds: seconds, rate: rate)
            box.apply(status: s, at: t)
        }
        for i in 0..<20 { read(1000 + Double(i), at: Double(i)) }
        #expect(box.timecodeOffset != nil && asked == 19)
        // Once a minute from here: no more asked for, and nothing stale between two readings.
        read(1079, at: 79)
        read(1139, at: 139)
        #expect(asked == 19 && box.timecodeOffset.map { abs($0 - 1000) < 0.05 } == true)
        #expect(box.timecodeRoll.timecode(now: 199, rate: rate) == Timecode().adding(seconds: 1199, rate: rate))
        #expect(ReportLine(age: 59, link: .relayed).text == "Normal operation · reported 59 s ago")
        #expect(TimecodeBox.severity(age: 59) == .ok)
        #expect(TimecodeBox.severity(age: TimecodeBox.staleAfter + 1) == .warning)
        #expect(TimecodeBox.severity(age: TimecodeBox.lostAfter + 1) == .alarm)
        // Set back 5 s on the box: the old readings must not go on saying it is in sync.
        read(1194, at: 199)
        #expect(box.timecodeOffset == nil && asked == 20)
        // Stopped: not measured, and not asked about over and over.
        read(1194, at: 259)
        #expect(box.timecodeOffset == nil && asked == 20)
    }
}
