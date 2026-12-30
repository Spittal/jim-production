import Foundation
import Testing
@testable import JimProduction

/// The real engine and the real fleet against a fake mesh (`FakeMesh`).
@Suite struct MeshEngine {
    private func settled(_ m: FakeMesh = FakeMesh(), _ seconds: Double = 40) -> FakeMesh {
        m.run(seconds)
        return m
    }
    private func text(_ log: DeviceLog) -> [String] { log.entries.map(\.text) }
    /// The log's end, with times, for when a test fails.
    private func tail(_ log: DeviceLog, _ n: Int = 16) -> Comment {
        Comment(rawValue: log.entries.suffix(n).map { "\($0.date.formatted(.dateTime.minute().second().secondFraction(.fractional(2)))) \($0.text)" }.joined(separator: " | "))
    }

    // MARK: Reading

    @Test func fourLinksReadEveryUnitSlowly() {
        let m = settled()
        #expect(m.linked.count == LinkPlan.entries)
        #expect(m.fleet.recorders.allSatisfy { $0.statusAt.map { m.t - $0 < 4 } ?? false && $0.unit != nil && $0.settings != nil })
        #expect(m.fleet.timecodes.allSatisfy { $0.status != nil })
        // Quiet once the boxes are measured: about 4 reads a second on links and 2 through the mesh.
        m.run(60)
        let from = m.writes.count
        m.run(60)
        #expect(Double(m.writes.count - from) / 60 < 8)
        #expect(m.fleet.timecodes.allSatisfy { m.t - $0.statusAt! < 70 })
        #expect(m.fleet.urgent.isEmpty)
    }

    /// Twenty minutes with audio checks going round, a lossy mesh and links that drop.
    @Test func whatHurtsUnitsIsNeverDone() {
        let m = FakeMesh(seed: 7)
        m.meshLoss = 0.15
        m.linkLoss = 0.02
        for i in 0..<20 {
            m.run(60)
            m.drop(m.mic(i % 14 + 1))
        }
        #expect(m.fleet.recorders.filter { $0.lastCheck?.signal == true }.count == 14)
        #expect(m.letGoTooSoon == 0)
        // A read can only follow an audio-off that was lost, twice over.
        #expect(m.readsWhileStreaming <= 5)
        #expect(m.mostLinks <= 7)
        #expect(m.fleet.recorders.allSatisfy { m.t - $0.statusAt! < 10 })
        #expect(m.fleet.urgent.isEmpty)
    }

    @Test func everyUnitsFirmwareIsRead() {
        let m = settled()
        #expect(m.fleet.units.allSatisfy { (u: any DeityUnit) in u.versions?.firmware == "2.2" })
        m.boxes[1].firmware = 0x23
        m.run(75)
        #expect(m.fleet.timecodes[1].versions?.firmware == "2.3")
    }

    /// Sidus handed out new ids after a round of Bluetooth resets (29 Dec 2026, scan1.log): the app's saved
    /// ones for seven units belonged to others.
    @Test func newNodeIdsArePickedUpFromTheUnits() {
        let m = FakeMesh()
        for (i, node) in [(6, 13), (7, 14), (8, 15), (13, 6), (14, 7), (15, 19), (16, 18), (17, 17), (18, 16)] { m.units[i - 1].node = node }
        // And one on an id nobody had.
        m.units[11].node = 20
        // One on another controller: it isn't heard advertising.
        m.units.forEach { $0.unheard = $0.isRecorder && $0.node < 14 || $0.node == 18 }
        m.run(60)
        #expect(m.fleet.urgent.isEmpty)
        for u in m.units {
            let node = m.fleet.unit(u.mac)?.record.node
            #expect(node == u.node, "\(u.record.name)") }
        #expect(m.fleet.timecodes.allSatisfy { $0.status != nil })
        m.fleet.setRecording(m.recorder(m.mic(7)), true)
        m.run(10)
        let rolling = m.mics.filter { $0.recording }.map { $0.mac }
        #expect(rolling == [m.mic(7).mac])
        m.fleet.setRecording(m.recorder(m.mic(7)), false)
        m.run(10)
        m.fleet.setRecordingAll(true)
        m.run(10)
        #expect(m.mics.filter { $0.recording }.count == 14)
    }

    @Test func twoUnitsOnOneIdAreReported() {
        let m = settled()
        m.mic(3).node = m.mic(4).node
        m.run(120)
        #expect(text(m.recorder(m.mic(3)).log).filter { $0.contains("both have node id 4") }.count == 1)
    }

    @Test func aHungUnitIsReportedOnceAndTheRestGoOn() {
        let m = settled()
        m.mic(1).hung = true
        m.run(180)
        #expect(m.fleet.urgent.count == 1 && m.fleet.urgent.first?.name == "MIC 1")
        #expect(m.fleet.recorders.dropFirst().allSatisfy { m.t - $0.statusAt! < 5 })
        #expect(m.recorder(m.mic(1)).health(now: m.t).isStale)
        // Power cycled: it comes back by itself.
        m.mic(1).hung = false
        m.run(120)
        #expect(m.t - m.recorder(m.mic(1)).statusAt! < 5)
    }

    // MARK: Recording: never "confirmed" unless it is

    @Test(arguments: 1...12) func recordAllInALossyMesh(seed: Int) {
        let m = FakeMesh(seed: UInt64(seed))
        m.meshLoss = 0.3
        m.linkLoss = 0.1
        m.run(40)
        m.fleet.setRecordingAll(true)
        #expect(m.fleet.recorders.allSatisfy { $0.pending != nil })
        m.run(9)
        #expect(m.fleet.recorders.allSatisfy { $0.pending == nil })
        for u in m.mics {
            let r = m.recorder(u), told = r.log.entries.contains { $0.text == "Recording confirmed by the unit" }
            #expect(!told || u.recording)
            #expect(told || r.alerts.contains("Start not confirmed by the unit after 8 s"))
        }
        #expect(m.mics.filter { $0.recording }.count == 14)
        #expect(m.fleet.urgent.count <= 1)
        m.run(5)
        m.fleet.setRecordingAll(false)
        m.run(9)
        #expect(m.mics.allSatisfy { !$0.recording })
    }

    /// Record All reaches every unit in the first second, not one after another.
    @Test func recordAllStartsTogether() {
        let m = settled()
        let asked = m.t
        m.fleet.setRecordingAll(true)
        m.run(3)
        #expect(m.mics.allSatisfy { $0.recording && $0.startedAt - asked < 1 })
        #expect(m.fleet.recorders.allSatisfy { $0.pending == nil })
    }

    @Test func aSilentUnitIsAnAlarmWithinEightSeconds() {
        let m = settled()
        let u = m.mic(9)
        u.hung = true
        m.fleet.setRecording(m.recorder(u), true)
        m.run(8.6)
        #expect(m.recorder(u).alerts == ["Start not confirmed by the unit after 8 s"])
    }

    /// The old engine sent every relayed command, and its one retry, through the same unit.
    /// Half an hour's take with audio checks, a lossy mesh and links that drop raises nothing; then a
    /// microphone dies and it is an alarm within 17 s.
    @Test func aMicLostWhileRecordingIsAnAlarmAndNothingElseIs() {
        let m = settled(FakeMesh(seed: 11))
        m.fleet.setRecordingAll(true)
        m.run(10)
        m.meshLoss = 0.15
        m.linkLoss = 0.02
        for i in 0..<30 {
            m.run(60)
            m.drop(m.mic(i % 14 + 1))
        }
        #expect(m.fleet.urgent.isEmpty, tail(m.fleet.log))
        m.mic(9).hung = true
        m.run(11)
        #expect(m.fleet.urgent.isEmpty)
        m.run(6)
        #expect(m.fleet.urgent.count == 1 && m.fleet.urgent.first?.name == "MIC 9")
        #expect(m.recorder(m.mic(9)).health(now: m.t).verdict == .lost(wasRecording: true))
    }

    @Test func aRetryGoesAnotherWay() {
        let m = settled()
        let entries = m.mics.filter { m.linked.contains($0.mac) }
        for e in entries.dropLast() { e.relaysNothing = true }
        let u = m.mic(12)
        m.fleet.setRecording(m.recorder(u), true)
        m.run(9)
        #expect(u.recording && m.recorder(u).alerts.isEmpty && m.recorder(u).pending == nil, tail(m.recorder(u).log))
    }

    @Test func aStopTakesTheStartsPlace() {
        let m = settled()
        let u = m.mic(10), r = m.recorder(u)
        m.fleet.setRecording(r, true)
        m.fleet.setRecording(r, false)
        m.run(9)
        #expect(!u.recording && r.pending == nil && r.alerts.isEmpty)
    }

    // MARK: Settings

    @Test func aSettingIsReadBack() {
        let m = FakeMesh(seed: 3)
        m.meshLoss = 0.25
        m.run(40)
        let u = m.mic(11), r = m.recorder(u)
        m.fleet.change(.gain(21), on: u.mac)
        m.run(11)
        #expect(u.gain == 21 && r.gain == 21 && r.pendingSettings.isEmpty && r.alerts.isEmpty)
        #expect(text(r.log).contains("Gain confirmed by the unit: 21 dB"))
    }

    /// Units acknowledge values they don't support, then ignore them (finding 70).
    @Test func anIgnoredValueIsReported() {
        let m = settled()
        let r = m.recorder(m.mic(11))
        m.fleet.change(.gain(20), on: r.id)
        m.run(11)
        #expect(r.pendingSettings.isEmpty)
        #expect(r.log.entries.last { $0.level == .warning }?.text == "Gain not confirmed: asked for 20 dB, it still reads 18 dB. The unit got it, and ignores values it doesn't support.")
    }

    /// Low cut and limiter need the unit's own link. The old engine kept one waiting command per unit:
    /// the second wiped out the first.
    @Test func twoCommandsWaitingForALinkBothArrive() throws {
        let m = settled()
        let u = m.mic(13), r = m.recorder(u)
        #expect(!m.linked.contains(u.mac))
        m.fleet.refresh(r)
        m.run(20)
        #expect(text(r.log).contains("Settings read again"))
        m.run(30)
        #expect(!m.linked.contains(u.mac))
        let track = try #require(r.track)
        m.fleet.change(.limiter(false, current: track), on: u.mac)
        m.run(0.1)
        m.fleet.change(.gain(24), on: u.mac)
        m.run(20)
        #expect(!u.limiter && u.gain == 24 && r.pendingSettings.isEmpty, tail(r.log))
    }

    @Test func refreshAllReadsEveryMicrophoneThroughTheMesh() {
        let m = settled()
        m.fleet.refreshAll()
        m.run(15)
        #expect(m.fleet.recorders.allSatisfy { text($0.log).contains("Settings read again") })
        #expect(m.linked.count <= LinkPlan.entries + 1)
    }

    @Test func clocksAreSetAndReadBack() {
        let m = FakeMesh(seed: 5)
        m.meshLoss = 0.2
        for u in m.mics { u.clockAhead = -40_000 }
        m.run(40)
        m.fleet.setAllClocks()
        m.run(12)
        #expect(m.mics.allSatisfy { abs($0.clockAhead) <= 2 })
        #expect(m.fleet.recorders.allSatisfy { text($0.log).contains("Date and time confirmed by the unit") })
    }

    @Test func aUnitThatGoesQuietIsOff() {
        let m = settled()
        let u = m.mic(14)
        m.fleet.turnOff(u.mac)
        m.run(8)
        #expect(!u.on && text(m.recorder(u).log).contains("Turned off"))
        // The operator did it: no alarm.
        #expect(m.fleet.urgent.isEmpty)
    }

    @Test func aRemovedUnitsCommandsEnd() {
        let m = settled()
        let u = m.mic(12)
        u.hung = true
        var ends: [CommandResult] = []
        m.fleet.pr2!.record(true, on: [Target(mac: u.mac, node: u.node)]) { _, r in ends.append(r) }
        m.run(1.5)
        m.fleet.remove(u.mac)
        m.run(20)
        #expect(ends == [.unconfirmed(acked: false)])
    }

    // MARK: Timecode

    @Test func timecodeIsSetOnOneBoxAndNoOther() {
        let m = FakeMesh(seed: 9)
        m.meshLoss = 0.25
        m.run(40)
        let box = m.boxes[2], others = m.units.filter { $0 !== box }.map(\.ahead)
        let start = Timecode(typed: "10:10:10:10", rate: FakeUnit.rate)!
        m.fleet.setTimecode(box.mac, to: .from(start, m.wall))
        let asked = m.t
        m.run(11) { m.fleet.timecodeSets.isEmpty }
        #expect(m.fleet.outcome?.ok == true)
        #expect(abs(box.ahead + asked - start.seconds(FakeUnit.rate)) < 0.3)
        #expect(m.units.filter { $0 !== box }.map(\.ahead) == others)
    }

    /// The owner's failed sync, 29 Dec 2026 18:59: the box's advert hadn't been heard since launch.
    @Test func syncAllDoesNotNeedTheBoxesAdvert() {
        let m = FakeMesh(seed: 2)
        let atem = m.boxes[0]
        atem.unheard = true
        m.run(60)
        m.fleet.confirming = .syncTo(atem.mac)
        m.run(3)
        m.fleet.syncAll(to: atem.mac)
        let asked = m.t
        m.run(40) { !m.fleet.sendingSync }
        // Its frames are out and taken. An audio check that has just ended can add 10 s.
        #expect(m.t - asked < 22)
        m.run(12)
        #expect(m.units.allSatisfy { $0.ahead == atem.ahead })
        m.run(70)
        #expect(m.fleet.outcome?.ok != false && m.fleet.syncRun == nil)
        #expect(text(m.fleet.log).contains("Sync verified on every unit"))
        #expect(m.linked.count >= LinkPlan.entries && !m.linked.contains(atem.mac))
        #expect(m.letGoTooSoon == 0)
    }

    /// Confirmed two seconds after the question opened, while the box is still being connected to.
    @Test(arguments: 1...10) func syncAllInALossyMesh(seed: Int) {
        let m = FakeMesh(seed: UInt64(seed) &* 77)
        m.meshLoss = 0.2
        m.linkLoss = 0.03
        m.run(60 + Double(seed) * 5)
        let source = m.boxes[seed % 4]
        source.unheard = true
        m.fleet.confirming = .syncTo(source.mac)
        m.run(2)
        m.fleet.syncAll(to: source.mac)
        m.fleet.confirming = nil
        #expect(m.fleet.syncRun != nil)
        m.run(200) { m.fleet.syncRun == nil }
        #expect(m.units.allSatisfy { $0.ahead == source.ahead }, tail(m.fleet.log))
        #expect(m.fleet.outcome?.ok != false && m.letGoTooSoon == 0, tail(m.fleet.log))
        m.run(20)
        #expect(m.fleet.recorders.allSatisfy { m.t - $0.statusAt! < 8 })
    }

    @Test func aUnitThatMissedTheSyncGetsItAgain() {
        let m = settled(FakeMesh(seed: 4), 60)
        let atem = m.boxes[0], missed = m.mic(6)
        missed.missesSyncs = 2
        m.fleet.syncAll(to: atem.mac)
        m.run(130) { m.fleet.syncRun == nil }
        #expect(text(m.fleet.log).contains("MIC 6 didn't acknowledge the sync: sending it again"), tail(m.recorder(missed).log))
        #expect(m.units.allSatisfy { $0.ahead == atem.ahead })
        #expect(text(m.fleet.log).contains("Sync verified on every unit"))
    }

    /// Started from its own button while the sync was connecting: nothing is sent.
    @Test func aRollingMicStopsASync() {
        let m = settled(FakeMesh(seed: 6), 60)
        let before = m.units.map(\.ahead)
        m.fleet.syncAll(to: m.boxes[0].mac)
        m.run(1)
        m.mic(8).recording = true
        m.mic(8).startedAt = m.t
        m.run(60)
        #expect(m.units.map(\.ahead) == before && m.mic(8).recording)
        #expect(m.fleet.outcome?.ok == false)
        #expect(m.linked.count >= LinkPlan.entries)
    }

    // MARK: Quitting

    @Test func quittingEndsTheStreamThenTheLinks() {
        let m = settled()
        m.fleet.openPage(m.mic(9).mac)
        m.run(15)
        #expect(m.mic(9).streaming)
        var closed = false
        m.engine.close { closed = true }
        m.run(1)
        #expect(!m.mic(9).streaming && !closed && m.linked.contains(m.mic(9).mac))
        m.run(13)
        #expect(closed && m.linked.isEmpty && m.letGoTooSoon == 0)
    }
}
