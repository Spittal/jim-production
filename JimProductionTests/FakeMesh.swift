import Foundation
@testable import JimProduction

/// A pretend PR-2 or TC-1: answers the frames the app sends as the hardware does
/// (docs/protocol/04-hardware-verification.md), in simulated time.
final class FakeUnit {
    let record: DeviceRecord
    var mac: String { record.mac }
    /// Its real id, which the app may have wrong.
    lazy var node = record.node!
    var firmware: UInt8 = 0x22
    var isRecorder: Bool { record.kind == .recorder }

    var on = true
    /// Advertises, links and takes audio on and off, but answers nothing else (kind B, finding 155).
    var hung = false
    /// Linked, it passes nothing on.
    var relaysNothing = false
    /// Its adverts never reach us.
    var unheard = false
    /// Takes this many syncs as if they weren't sent.
    var missesSyncs = 0
    var recording = false
    var startedAt = 0.0
    var gain = 18
    var lowCut: UInt8 = 75
    var limiter = true
    var userBits: [UInt8] = [0, 0, 0, 0]
    /// Seconds its timecode is ahead of the simulation's clock.
    var ahead: Double
    var clockAhead = 0.0
    var streaming = false
    var streamEndedAt = -Double.infinity

    init(_ r: DeviceRecord, ahead: Double) {
        record = r
        self.ahead = ahead
    }

    static let rate = FrameRate(index: 1, extended: 0)!

    private static func put(_ d: inout [UInt8], _ start: Int, _ count: Int, _ v: Int) {
        for i in 0..<count where v >> i & 1 == 1 { d[(start + i) / 8] |= 1 << UInt8((start + i) % 8) }
    }

    private func putTimecode(_ d: inout [UInt8], from: Int, at t: Double) {
        let tc = Timecode().adding(seconds: t + ahead, rate: Self.rate)
        Self.put(&d, from, 5, tc.hours); Self.put(&d, from + 5, 6, tc.minutes); Self.put(&d, from + 11, 6, tc.seconds); Self.put(&d, from + 17, 6, tc.frames)
    }

    func block(_ h: Vega.Header, at t: Double, wall: Date) -> [UInt8] {
        var d = Vega.zeros(14)
        switch h {
        case .recLive1:
            putTimecode(&d, from: 1, at: t)
            let e = recording ? Int(t - startedAt) : 0
            Self.put(&d, 24, 10, e / 3600); Self.put(&d, 34, 6, e / 60 % 60); Self.put(&d, 40, 6, e % 60)
            Self.put(&d, 46, 10, 40)
            Self.put(&d, 68, 6, 30); Self.put(&d, 74, 6, 30)
            Self.put(&d, 86, 3, recording ? RecordState.recording.rawValue : RecordState.stopped.rawValue)
        case .recLive2: d = [0x25, 0x10, 0, 0, 0, UInt8(gain), 9, UInt8(gain)] + Vega.zeros(6)
        case .general2:
            d.replaceSubrange(0..<7, with: Array(UnitSetting.padded(record.name).utf8))
            d[8] = 0x40
            d[10] = 1 << 1
        case .general:
            if isRecorder { d = DeviceClock(wall.addingTimeInterval(clockAhead)).encoded }
            d.replaceSubrange(0..<5, with: [0x48, 0x20, 0x10, firmware, 0x10])
        case .tcLive:
            d[0] = 1
            putTimecode(&d, from: 17, at: t)
            d[7] = 4
            d.replaceSubrange(9..<13, with: userBits)
        case .file3: d[1] = 0x40
        case .all: break
        }
        return d
    }

    /// Does what a write says; the error it answers with.
    func take(_ h: Vega.Header, mask: UInt16, _ d: [UInt8], at t: Double, wall: Date) -> Int {
        switch (h, mask) {
        case (.recLive1, 0x0100):
            let go = d[10] >> 6 == 1
            if go, !recording { startedAt = t }
            recording = go
        case (.recLive2, 0x0050):
            // Not in its list: acknowledged and ignored (finding 70).
            if Int(d[5]) % 3 == 0 { gain = Int(d[5]) }
        case (.tcLive, 0x0C00):
            let bits = Timecode(Bits(d[2..<5]), from: 1)
            ahead = bits.seconds(Self.rate) - t
        case (.general, 0x0800):
            if recording { return 2002 }
            if let c = DeviceClock(general: d)?.date() { clockAhead = c.timeIntervalSince(wall) }
        case (.general, 0x0100): on = false
        case (.tcLive, 0x0008): userBits = Array(d[9..<13])
        default: break
        }
        return 0
    }

    func reply(_ header: UInt8, mask: UInt16, _ data: [UInt8], error: Int = 0) -> [UInt8] {
        var p: [UInt8] = [header, UInt8(mask >> 8), UInt8(mask & 0xFF)] + data + [UInt8(error >> 8), UInt8(error & 0xFF)]
        p.append(p.checksum &+ p[0])
        let frame = [0xB5, 0x1E, 0x5A, 0xDB, 0x74, UInt8(node)] + [UInt8](hex: String(mac.suffix(6)))! + p
        return frame + [frame.checksum]
    }

    func bigLive(at t: Double, wall: Date) -> [UInt8] {
        let r = block(.recLive1, at: t, wall: wall)
        var b = Vega.zeros(185)
        b.replaceSubrange(0..<3, with: [0xA3, 0x03, 0x01])
        for i in 0..<3 { b[11 + i] = r[i] }
        for i in 3..<10 { b[11 + i + 2] = r[i] }
        b[11 + 4] = 0x40
        b[11 + 13] = UInt8(recording ? RecordState.recording.rawValue : RecordState.stopped.rawValue) << 1
        b[11 + 19] = UInt8(gain)
        b[184] = b[0..<184].checksum
        return b
    }

    func trackReply() -> [UInt8] {
        var b = Vega.zeros(185)
        b.replaceSubrange(0..<3, with: [0xA3, 0x02, 0x82])
        b[11 + 3] = 0x20 | (limiter ? 0x40 : 0)
        b[11 + 7] = lowCut
        b[184] = b[0..<184].checksum
        return b
    }
}

/// The units, the radio between them and the Mac, the engine and the app's fleet, in simulated time.
/// Same seed, same run.
final class FakeMesh: Wire {
    private(set) var t = 1000.0
    private let start = Date(timeIntervalSince1970: 1_798_560_000)
    var wall: Date { start.addingTimeInterval(t - 1000) }
    private var random: UInt64
    let units: [FakeUnit]
    private(set) var engine: Engine!
    private(set) var fleet: Fleet!

    /// Chance that one hop through the mesh is lost, and that a write on a link is.
    var meshLoss = 0.0
    var linkLoss = 0.0
    /// Seconds a connection takes.
    var connectTakes = 1.0...3.0

    private var events: [(at: Double, run: () -> Void)] = []
    private(set) var linked: Set<String> = []
    private var known: Set<String> = []
    private var scanning = false
    private var lastAdvert: [String: Double] = [:]
    private var seq: UInt16 = 0

    /// Every write, for the checks on what the app does to the units.
    private(set) var writes: [(at: Double, to: String, packet: Vega.Packet)] = []
    /// Status reads sent to a unit while it streamed (finding 139: they jam the other links).
    private(set) var readsWhileStreaming = 0
    /// Links let go sooner than `LinkPlan.afterStream` after the unit's stream (finding 169).
    private(set) var letGoTooSoon = 0
    private(set) var mostLinks = 0

    init(recorders: Int = 14, boxes: Int = 4, seed: UInt64 = 1, known all: Bool = true) {
        random = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        let mics = (0..<recorders).map { DeviceRecord(kind: .recorder, mac: String(format: "A4C138D0%04X", 0x100 + $0), node: $0 + 1, name: "MIC \($0 + 1)") }
        let tcs = (0..<boxes).map { DeviceRecord(kind: .timecode, mac: String(format: "10A56251%04X", 0x200 + $0), node: 15 + $0, name: "TC \($0 + 1)") }
        units = (mics + tcs).enumerated().map { FakeUnit($1, ahead: 3000 + Double($0) * 40) }
        if all { known = Set(units.map(\.mac)) }
        let library = Library(network: NetworkID(hex: "5ADB74"), devices: mics + tcs)
        fleet = Fleet(library: library, libraryURL: nil, logDirectory: nil, clock: { [unowned self] in t })
        engine = Engine(wire: self, now: { [unowned self] in t }, wall: { [unowned self] in wall }) { [unowned self] tell in tell(fleet) }
        for d in fleet.units { d.log.dateNow = { [unowned self] in wall } }
        fleet.log.dateNow = { [unowned self] in wall }
        fleet.transport = engine
        engine.update(network: library.network, devices: library.devices)
        engine.bluetoothOn()
    }

    func mic(_ n: Int) -> FakeUnit { units[n - 1] }
    var mics: [FakeUnit] { units.filter(\.isRecorder) }
    var boxes: [FakeUnit] { units.filter { !$0.isRecorder } }
    func recorder(_ u: FakeUnit) -> Recorder { fleet.recorder(u.mac)! }

    private func chance() -> Double {
        random ^= random << 13; random ^= random >> 7; random ^= random << 17
        return Double(random >> 11) / Double(1 << 53)
    }
    private func after(_ s: Double, _ run: @escaping () -> Void) { events.append((t + s, run)) }

    // MARK: Time

    private var ticks = 0
    func run(_ seconds: Double, until done: () -> Bool = { false }) {
        let end = t + seconds
        while t < end - 1e-9, !done() {
            t += Engine.tickEvery
            ticks += 1
            let due = events.filter { $0.at <= t }.sorted { $0.at < $1.at }
            events.removeAll { $0.at <= t }
            for e in due { e.run() }
            for u in units where u.on && u.streaming && linked.contains(u.mac) {
                for _ in 0..<2 {
                    seq &+= 1
                    let block = [UInt8](repeating: 0x88, count: 4) + [UInt8(seq >> 8), UInt8(seq & 0xFF)] + Vega.zeros(4) + (0..<160).map { UInt8(truncatingIfNeeded: $0 &* 37) }
                    engine.received(block, from: u.mac)
                }
            }
            if scanning { for u in units where u.on && !u.unheard && !linked.contains(u.mac) { advertise(u) } }
            engine.tick()
            if ticks % 10 == 0 { fleet.tick() }
        }
    }

    private func advertise(_ u: FakeUnit) {
        guard t - (lastAdvert[u.mac] ?? -.infinity) >= (u.isRecorder ? 1 : 20) else { return }
        lastAdvert[u.mac] = t
        known.insert(u.mac)
        let product = u.isRecorder ? "DE0100000005" : "DE0100000001"
        let name = Array(UnitSetting.padded(u.record.name).utf8).hex
        let a = DeityAdvert([UInt8](hex: "F603B031" + product + u.mac + String(format: "%02X", u.node) + "5ADB74" + name + "015D")!)!
        engine.advertised(a)
        fleet.advert(Discovered(id: u.mac, kind: u.record.kind, name: a.name, advert: a, rssi: -50, seenAt: t))
    }

    // MARK: Wire

    let isOn = true
    let otherLinks = 0
    let otherMissing = false
    func canConnect(_ mac: String) -> Bool { known.contains(mac) }
    func scan(_ on: Bool) { scanning = on }
    func ready(_ mac: String, for packet: Vega.Packet) -> Bool { linked.contains(mac) }

    private var connecting: [String: Int] = [:]
    func connect(_ mac: String, listen: Bool) {
        let id = (connecting[mac] ?? 0) + 1
        connecting[mac] = id
        after(connectTakes.lowerBound + chance() * (connectTakes.upperBound - connectTakes.lowerBound)) { [self] in
            guard connecting[mac] == id, let u = units.first(where: { $0.mac == mac }), u.on else { return }
            linked.insert(mac)
            mostLinks = max(mostLinks, linked.count)
            engine.connected(mac)
            after(0.2) { [self] in
                guard linked.contains(mac) else { return }
                engine.writable(mac)
                if listen { engine.hears(mac, big: false); engine.hears(mac, big: true) }
            }
        }
    }

    func disconnect(_ mac: String) {
        connecting[mac] = (connecting[mac] ?? 0) + 1
        guard linked.contains(mac), let u = units.first(where: { $0.mac == mac }) else { return }
        if u.isRecorder, u.streaming || t - u.streamEndedAt < LinkPlan.afterStream - 0.5 { letGoTooSoon += 1 }
        after(0.05) { [self] in
            linked.remove(mac)
            engine.disconnected(mac, why: nil)
        }
    }

    /// The link drops by itself.
    func drop(_ u: FakeUnit) {
        guard linked.remove(u.mac) != nil else { return }
        engine.disconnected(u.mac, why: "out of range")
    }

    func write(_ packet: Vega.Packet, to mac: String) {
        writes.append((t, mac, packet))
        guard linked.contains(mac), let u = units.first(where: { $0.mac == mac }), u.on, chance() >= linkLoss else { return }
        let b = [UInt8](packet.data)
        packet.isBig ? big(b, u) : live(b, u)
    }

    private func hear(_ bytes: [UInt8], on mac: String, after s: Double) {
        after(s) { [self] in if linked.contains(mac) { engine.received(bytes, from: mac) } }
    }

    private func big(_ b: [UInt8], _ u: FakeUnit) {
        switch (b[0], b[1], b[2]) {
        case (0xA8, 0x04, let on):
            guard !u.hung else { return }
            if u.streaming, on == 0 { u.streamEndedAt = t }
            u.streaming = on == 1
        case _ where u.hung: break
        case (0xA3, 0x03, _): hear(u.bigLive(at: t, wall: wall), on: u.mac, after: 0.05)
        case (0xA3, 0x02, _): hear(u.trackReply(), on: u.mac, after: 0.05)
        case (0xA3, 0x82, _):
            let mask = UInt16(b[11 + 12]) << 8 | UInt16(b[11 + 13])
            if mask == 0x0040 { u.lowCut = b[11 + 7] }
            if mask == 0x0400 { u.limiter = b[11 + 3] & 0x40 != 0 }
        default: break
        }
    }

    private func live(_ b: [UInt8], _ u: FakeUnit) {
        if b[0] == 0xA0 {
            let r: [UInt8] = [0xB8, 0x07, 0x5A, 0xDB, 0x74, 1]
            hear(r + [r.checksum], on: u.mac, after: 0.05)
            return
        }
        guard b[0] == 0xA3, b.count == 27 else { return }
        if u.streaming { readsWhileStreaming += 1; return }
        guard !u.hung else { return }
        let map = Int(b[5]) << 16 | Int(b[6]) << 8 | Int(b[7])
        let header = b[8], mask = UInt16(b[9]) << 8 | UInt16(b[10]), data = Array(b[11..<25])
        guard let block = Vega.Header(rawValue: header & 0x7F) else { return }
        let isSync = header == 0xD4 && mask == 0x1808
        for v in units where map >> (v.node - 1) & 1 == 1 && v.on && !v.hung {
            let own = v === u
            // A unit with a link takes frames only from it (finding 149).
            if !own, linked.contains(v.mac) || u.relaysNothing || chance() < meshLoss { continue }
            let there = own ? 0.03 : 0.05 + chance() * 0.2
            if isSync { sync(v, from: u, real: data[1] == 0x30, data, after: there); continue }
            after(there) { [self] in
                guard v.on, !v.streaming else { return }
                let r: [UInt8]
                if header & 0x80 != 0 {
                    let error = v.take(block, mask: mask, data, at: t, wall: wall)
                    r = v.reply(header, mask: mask, data, error: error)
                } else {
                    r = v.reply(header, mask: 0xFFFF, v.block(block, at: t, wall: wall))
                }
                answer(r, of: v, own: own)
            }
        }
    }

    /// Back through the mesh, to every link that isn't streaming.
    private func answer(_ r: [UInt8], of v: FakeUnit, own: Bool) {
        for mac in linked {
            guard let w = units.first(where: { $0.mac == mac }), !w.streaming, !w.hung else { continue }
            if mac == v.mac { hear(r.dropLast() + [r.last! &+ 1], on: mac, after: 0.03) } else if chance() >= meshLoss { hear(r, on: mac, after: 0.05 + chance() * 0.3) }
        }
    }

    /// Units take the source's timecode within 3 s of the second phase, and acknowledge it 3 to 8 s
    /// after; the source acknowledges only the first (sync-atem.trace).
    private func sync(_ v: FakeUnit, from u: FakeUnit, real: Bool, _ d: [UInt8], after there: Double) {
        let ack = v.reply(0xD4, mask: 0x1000, [0, d[1]] + Vega.zeros(12))
        guard real else { after(there) { [self] in answer(ack, of: v, own: v === u) }; return }
        guard v !== u else { return }
        guard v.missesSyncs == 0 else {
            // Each phase goes out twice.
            after(1) { v.missesSyncs = max(0, v.missesSyncs - 1) }
            return
        }
        after(there + 1 + chance() * 2) {
            v.ahead = u.ahead
            v.userBits = Array(d[9..<13])
            v.recording = false
        }
        after(there + 3 + chance() * 5) { [self] in answer(ack, of: v, own: false) }
    }
}
