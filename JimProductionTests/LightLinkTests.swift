import Foundation
import Testing
@testable import JimProduction

/// Pretend Neewer lights behind `LightLinks`, in simulated time: what CoreBluetooth and the panels do
/// as far as other projects have reported it (docs/research/02-neewer-lights.md). None of it has
/// been seen on our own lights.
final class FakeLights: LightWire {
    final class Unit {
        let id: String
        var panel: MockPanel
        /// The Mac has met it before, so it can be connected to without an advert.
        var known = true
        var powered = true
        /// Linked, but takes nothing and answers nothing: the half-dead link. A new link clears it.
        var deaf = false
        var hasService = true
        var hasCommand = true
        /// Connects that fail before one works.
        var failsConnects = 0
        var linked = false
        var connectWanted = false
        /// Every frame written to it, heard or not.
        var frames: [(at: Double, bytes: [UInt8])] = []
        /// Links the app closed itself.
        var closed = 0

        init(id: String, model: LightModel) {
            self.id = id
            panel = MockPanel(model: model)
        }
    }

    var isOn = true
    var t = 0.0
    weak var links: LightLinks?
    private(set) var units: [String: Unit] = [:]
    /// What CoreBluetooth will report on the next turn.
    private var pending: [() -> Void] = []

    func add(_ id: String, _ model: LightModel) -> Unit {
        let u = Unit(id: id, model: model)
        units[id] = u
        return u
    }

    func knownLights(_ ids: [String]) -> [String] { ids.filter { units[$0]?.known == true } }

    func connectLight(_ id: String) { units[id]?.connectWanted = true }

    func disconnectLight(_ id: String) {
        guard let u = units[id] else { return }
        u.connectWanted = false
        guard u.linked else { return }
        u.linked = false
        u.closed += 1
        pending.append { [weak self] in self?.links?.disconnected(id, why: nil) }
    }

    func discoverLight(_ id: String) {
        guard let u = units[id] else { return }
        pending.append { [weak self] in
            guard u.linked else { return }
            self?.links?.discovered(id, !u.hasService ? .noService(found: ["180A"]) : u.hasCommand ? .ready : .noCommand)
        }
    }

    func lightReady(_ id: String) -> Bool { units[id]?.linked ?? false }

    func writeLight(_ frame: [UInt8], to id: String) {
        guard let u = units[id], u.linked else { return }
        u.frames.append((t, frame))
        guard !u.deaf else { return }
        if case .reply(let bytes) = u.panel.take(frame) {
            pending.append { [weak self] in self?.links?.received(id, bytes) }
        }
    }

    func readLightSignal(_ id: String) {
        guard let u = units[id], u.linked, !u.deaf else { return }
        pending.append { [weak self] in self?.links?.signal(id, rssi: -60) }
    }

    /// One turn: waiting connects complete if the light is on, and what was queued is reported.
    func step() {
        for u in units.values where isOn && u.connectWanted && !u.linked && u.powered {
            let id = u.id
            u.connectWanted = false
            if u.failsConnects > 0 {
                u.failsConnects -= 1
                pending.append { [weak self] in self?.links?.connectFailed(id, why: "Timed out") }
            } else {
                u.linked = true
                u.deaf = false
                pending.append { [weak self] in self?.links?.connected(id) }
            }
        }
        let due = pending
        pending = []
        for work in due { work() }
    }

    /// The light loses power: its link dies, and it will come back at its own setting.
    func cutPower(_ id: String) {
        guard let u = units[id] else { return }
        u.powered = false
        u.panel.powerCut()
        guard u.linked else { return }
        u.linked = false
        pending.append { [weak self] in self?.links?.disconnected(id, why: "The connection has timed out unexpectedly.") }
    }

    /// The Mac's Bluetooth goes off: every link is gone, and no disconnects are reported.
    func bluetoothOff() {
        isOn = false
        pending = []
        for u in units.values {
            u.linked = false
            u.connectWanted = false
        }
    }
}

/// The real path for a light, minus CoreBluetooth: fleet, transport, `LightLinks`, sender, frames,
/// and a fake light reading them.
private final class LightRig: Transport {
    final class Clock { var t = 0.0 }

    let clock = Clock()
    let wire = FakeLights()
    let fleet: Fleet
    let links: LightLinks
    let records: [DeviceRecord]

    init(_ models: [LightModel?] = [.rgb660Pro, .cb120b]) {
        records = models.enumerated().map { i, m in
            DeviceRecord(kind: .light, mac: "00000000-0000-0000-0000-00000000000\(i + 1)", node: nil, name: "LIGHT \(i + 1)", model: m)
        }
        let fleet = Fleet(library: Library(network: nil, devices: records), libraryURL: nil, logDirectory: nil, clock: { [clock] in clock.t })
        self.fleet = fleet
        links = LightLinks(wire: wire, now: { [clock] in clock.t }) { work in work(fleet) }
        wire.links = links
        for (r, m) in zip(records, models) { _ = wire.add(r.mac, m ?? .rgb660Pro) }
        fleet.transport = self
    }

    func setLight(_ id: String, to state: LightState) { links.set(id, to: state) }

    /// The app launches: the links are told which lights are added.
    func start() { links.update(records) }

    /// The radio's 50 ms tick, and the fleet's fade step every 100 ms, for `seconds`.
    func run(_ seconds: Double) {
        let end = clock.t + seconds
        var n = 0
        while clock.t < end - 1e-9 {
            clock.t += 0.05
            wire.t = clock.t
            n += 1
            wire.step()
            links.tick()
            if n.isMultiple(of: 2), fleet.fade != nil { fleet.stepFade() }
        }
    }

    func light(_ i: Int) -> Light { fleet.lights[i] }
    func unit(_ i: Int) -> FakeLights.Unit { wire.units[records[i].mac]! }
    func logged(_ i: Int, _ prefix: String) -> Bool { light(i).log.entries.contains { $0.text.hasPrefix(prefix) } }
}

@Suite struct LightLinking {
    private let day = LightState.white(80, 5600)
    private let night = LightState.white(20, 3200)

    @Test func aLightNeverSetIsOnlyAskedWhetherItIsOn() {
        let rig = LightRig()
        rig.start()
        rig.run(3)
        for i in 0..<2 {
            #expect(rig.light(i).link == .polling && rig.light(i).state == nil)
            #expect(rig.unit(i).frames.map(\.bytes) == [Neewer.powerQuery])
        }
        #expect(rig.light(0).reportedOn == false)
    }

    @Test func aLightTheMacHasNotMetWaitsForItsAdvert() {
        let rig = LightRig()
        rig.unit(0).known = false
        rig.start()
        rig.run(1)
        #expect(rig.light(0).link == .notSeen && rig.light(1).ready)
        #expect(rig.links.anyMissing)
        rig.links.advertised(rig.records[0].mac)
        rig.run(1)
        #expect(rig.light(0).ready && !rig.links.anyMissing)
    }

    @Test func theSavedSettingIsSentWhenALightLinks() {
        let rig = LightRig()
        rig.fleet.restore(LightFile(settings: [rig.records[0].mac: day, rig.records[1].mac: night]))
        rig.start()
        rig.run(3)
        #expect(rig.unit(0).panel.shows == day && rig.light(0).delivered == day)
        #expect(rig.unit(1).panel.shows == night && rig.light(1).delivered == night)
        #expect(rig.logged(0, "Linked: setting it to 80%"))
    }

    @Test func aLightThatLostPowerIsSetAgain() {
        let rig = LightRig()
        rig.start()
        rig.run(1)
        for i in 0..<2 { rig.fleet.set(rig.light(i), to: day) }
        rig.run(3)
        for i in 0..<2 {
            rig.wire.cutPower(rig.records[i].mac)
            rig.run(1)
            #expect(!rig.light(i).ready && rig.light(i).state == day && rig.light(i).delivered == nil)
            #expect(rig.unit(i).panel.shows != day)
            // The connect waits for as long as the light is off.
            rig.run(30)
            #expect(!rig.light(i).ready)
            rig.unit(i).powered = true
            rig.run(3)
            #expect(rig.unit(i).panel.shows == day && rig.light(i).delivered == day, "light \(i + 1)")
        }
    }

    @Test func whatWasAskedWhileALightWasAwayIsWhereItComesBack() {
        let rig = LightRig()
        rig.start()
        rig.run(1)
        for i in 0..<2 { rig.fleet.set(rig.light(i), to: day) }
        rig.run(3)
        rig.wire.cutPower(rig.records[0].mac)
        rig.wire.cutPower(rig.records[1].mac)
        rig.run(1)
        rig.fleet.apply(LightScene(name: "Night", fade: 3, lights: [rig.records[0].mac: night]))
        rig.fleet.set(rig.light(1), to: LightState(on: false, brightness: 80, colour: .white(kelvin: 5600, gm: 0)))
        let written = rig.unit(0).frames.count + rig.unit(1).frames.count
        rig.run(5)
        #expect(rig.unit(0).frames.count + rig.unit(1).frames.count == written)
        rig.unit(0).powered = true
        rig.unit(1).powered = true
        rig.run(3)
        #expect(rig.unit(0).panel.shows == night)
        // It came back on at full, and is put in standby.
        #expect(rig.unit(1).panel.shows.on == false)
    }

    @Test func aHalfDeadLinkIsDroppedRemadeAndTheLightSetAgain() {
        let rig = LightRig([.rgb660Pro])
        rig.start()
        rig.run(1)
        rig.fleet.set(rig.light(0), to: day)
        rig.run(3)
        rig.unit(0).deaf = true
        rig.fleet.set(rig.light(0), to: night)
        rig.run(3)
        // Written, never heard, and nothing says so yet.
        #expect(rig.unit(0).panel.shows == day && rig.light(0).ready)
        rig.run(LightLinks.rssiEvery * Double(LightLinks.rssiMissesAllowed) + LightLinks.rssiTimeout + 5)
        #expect(rig.unit(0).closed == 1)
        #expect(rig.logged(0, "No answer to 3 signal checks"))
        #expect(rig.light(0).ready && rig.unit(0).panel.shows == night && rig.light(0).delivered == night)
    }

    @Test func aHealthyLinkIsNeverDropped() {
        let rig = LightRig()
        rig.start()
        rig.run(600)
        #expect(rig.unit(0).closed == 0 && rig.unit(1).closed == 0)
        #expect(rig.light(0).rssi == -60)
        // Nothing but the power check in ten minutes: an idle light is left alone.
        #expect(rig.unit(0).frames.count == 1)
    }

    @Test func framesAreNeverCloserThanThePace() {
        let rig = LightRig()
        rig.start()
        rig.run(1)
        for i in 0..<2 { rig.fleet.set(rig.light(i), to: day) }
        rig.run(2)
        rig.fleet.apply(LightScene(name: "Night", fade: 3, lights: [rig.records[0].mac: night, rig.records[1].mac: night]))
        rig.run(1)
        rig.wire.cutPower(rig.records[0].mac)
        rig.run(1)
        rig.unit(0).powered = true
        rig.run(6)
        for i in 0..<2 {
            let times = rig.unit(i).frames.map(\.at)
            #expect(zip(times, times.dropFirst()).allSatisfy { $1 - $0 >= LightSender.interval - 1e-9 }, "light \(i + 1)")
            #expect(rig.unit(i).panel.shows == night, "light \(i + 1)")
        }
    }

    @Test func aFailedConnectIsTriedAgain() {
        let rig = LightRig([.rgb660Pro])
        rig.unit(0).failsConnects = 2
        rig.start()
        rig.run(1)
        #expect(rig.light(0).link == .connecting(attempt: 2))
        rig.run(2 * LightLinks.retryAfter + 1)
        #expect(rig.light(0).ready)
    }

    @Test func aDeviceWithoutTheNeewerServiceIsSentNothing() {
        let rig = LightRig([.rgb660Pro, .rgb660Pro])
        rig.unit(0).hasService = false
        rig.unit(1).hasCommand = false
        rig.fleet.restore(LightFile(settings: [rig.records[0].mac: day, rig.records[1].mac: day]))
        rig.start()
        rig.run(3)
        #expect(rig.light(0).link == .failed("Not a Neewer light we know"))
        #expect(rig.light(1).link == .failed("No command characteristic"))
        #expect(rig.unit(0).frames.isEmpty && rig.unit(1).frames.isEmpty)
    }

    @Test func aLightOfUnknownModelIsSentNothing() {
        let rig = LightRig([nil])
        rig.start()
        rig.run(2)
        #expect(rig.light(0).link == .polling && !rig.light(0).controllable)
        rig.fleet.set(rig.light(0), to: day)
        rig.fleet.allLightsOff()
        rig.run(2)
        #expect(rig.unit(0).frames.isEmpty && rig.light(0).state == nil)
    }

    @Test func quittingLetsEveryLinkGoAndSendsNothingMore() {
        let rig = LightRig([.rgb660Pro, .cb120b, .rgb660Pro])
        rig.unit(2).powered = false
        rig.start()
        rig.run(1)
        for i in 0..<2 { rig.fleet.set(rig.light(i), to: day) }
        rig.run(3)
        // Mid-fade, with a connect to the third still waiting.
        rig.fleet.apply(LightScene(name: "Night", fade: 3, lights: [rig.records[0].mac: night, rig.records[1].mac: night]))
        rig.run(1)
        let written = (0..<3).map { rig.unit($0).frames.count }
        rig.links.close()
        rig.run(1)
        #expect(rig.links.linkCount == 0)
        #expect(rig.unit(0).closed == 1 && rig.unit(1).closed == 1)
        #expect((0..<3).allSatisfy { !rig.unit($0).linked && !rig.unit($0).connectWanted })
        // Nothing reconnects or is written afterwards, whatever happens.
        rig.unit(2).powered = true
        rig.links.advertised(rig.records[2].mac)
        rig.links.connectKnown()
        rig.run(5)
        #expect((0..<3).map { rig.unit($0).frames.count } == written)
        #expect((0..<3).allSatisfy { !rig.unit($0).linked })
        #expect(rig.logged(0, "Link closed"))
    }

    @Test func aRemovedLightsLinkIsLetGo() {
        let rig = LightRig()
        rig.start()
        rig.run(2)
        rig.links.update([rig.records[0]])
        rig.run(2)
        #expect(rig.unit(1).closed == 1 && !rig.unit(1).linked && !rig.unit(1).connectWanted)
        #expect(rig.unit(0).linked && rig.links.linkCount == 1)
    }

    @Test func bluetoothOffAndOnLinksAndSetsAgain() {
        let rig = LightRig([.rgb660Pro])
        rig.start()
        rig.run(1)
        rig.fleet.set(rig.light(0), to: day)
        rig.run(3)
        rig.wire.bluetoothOff()
        rig.links.bluetoothDown("Bluetooth is off")
        rig.run(1)
        #expect(rig.light(0).link == .notSeen && rig.light(0).state == day && rig.links.linkCount == 0)
        let written = rig.unit(0).frames.count
        rig.wire.isOn = true
        rig.links.connectKnown()
        rig.run(3)
        #expect(rig.light(0).ready && rig.light(0).delivered == day)
        #expect(rig.unit(0).frames.count > written)
    }
}
