import Foundation

/// A probe capture log (`research/tools/*.log`) as notifications the fleet can ingest.
///
/// Lines look like `   4.624 RX[0C74] FF03 len=30 B5 1E …` (multi-link mode, tagged with the
/// link's MAC tail) or `   2.204 RX FF03 len=7 …` (single link). `MATCH` lines give MACs and names.
struct CaptureLog {
    struct Notification {
        let t: Double
        /// What `Fleet.ingest` matches against device MACs: a tag or a full MAC.
        let link: String
        let bytes: [UInt8]
    }

    var notifications: [Notification] = []
    var network: NetworkID?
    var devices: [DeviceRecord] = []
    /// MACs of the recorders whose own link streamed audio or answered big-packet reads.
    var streamed: Set<String> = []

    init(path: String) throws {
        let text = try String(contentsOfFile: path, encoding: .utf8)
        var linkMACs: [String: (mac: String, name: String)] = [:]
        var singleLink: (mac: String, name: String)?
        for raw in text.split(separator: "\n") {
            let f = raw.split(separator: " ")
            guard f.count >= 3, let t = Double(f[0]) else { continue }
            if f[1] == "MATCH" {
                let name = raw.range(of: "name='").map { r in
                    String(raw[r.upperBound...].prefix { $0 != "'" }).trimmingCharacters(in: .whitespaces)
                } ?? ""
                if let m = raw.range(of: "mfg=") {
                    let mfg = raw[m.upperBound...].split(separator: " ").compactMap { UInt8($0, radix: 16) }
                    if let a = DeityAdvert(mfg) { singleLink = (a.mac, a.name) }
                } else if f[2].count == 12 {
                    linkMACs[String(f[2].suffix(4))] = (String(f[2]), name)
                }
                continue
            }
            guard f[1].hasPrefix("RX"), f.count >= 4, f[2] == "FF03" || f[2] == "7FCB" else { continue }
            let tag = f[1] == "RX" ? (singleLink?.mac ?? "") : String(f[1].dropFirst(3).dropLast())
            let bytes = f[4...].compactMap { UInt8($0, radix: 16) }
            notifications.append(Notification(t: t, link: tag, bytes: bytes))
        }
        if let s = singleLink { linkMACs[s.mac] = s }
        deriveDevices(linkMACs)
    }

    /// Devices from what the log shows: links that streamed or answered big-packet reads are
    /// recorders; nodes that answered relayed reads are recorders if they sent RecLive blocks,
    /// timecode boxes if they only sent TcLive.
    private mutating func deriveDevices(_ links: [String: (mac: String, name: String)]) {
        struct Seen { var node = 0, headers = Set<UInt8>(), name: String? }
        var byTail: [String: Seen] = [:]
        var streamingLinks = Set<String>()
        for n in notifications {
            switch Incoming.parse(n.bytes) {
            case .reply(let r):
                let tail = r.macTail.hex
                var s = byTail[tail] ?? Seen()
                s.node = r.node
                s.headers.insert(r.kind)
                if r.kind == Vega.Header.general2.rawValue, !r.isWriteAck { s.name = UnitInfo(general2: r.data).name }
                byTail[tail] = s
                if network == nil { network = NetworkID(bytes: Array(n.bytes[2..<5])) }
            case .audio, .live:
                streamingLinks.insert(n.link)
            default:
                break
            }
        }
        func fullMAC(_ tail: String) -> String {
            links.values.first { $0.mac.hasSuffix(tail) }?.mac ?? tail
        }
        for (tail, s) in byTail.sorted(by: { $0.value.node < $1.value.node }) {
            let recorder = !s.headers.isDisjoint(with: [0x4C, 0x4D, 0x66])
            guard recorder || s.headers.contains(0x54) else { continue }
            let mac = fullMAC(tail)
            let name = s.name ?? links.values.first { $0.mac == mac }?.name ?? "Node \(s.node)"
            devices.append(DeviceRecord(kind: recorder ? .recorder : .timecode, mac: mac, node: s.node, name: name))
        }
        for link in streamingLinks.sorted() {
            if let d = devices.first(where: { $0.mac.hasSuffix(link) }) {
                streamed.insert(d.mac)
                continue
            }
            let known = links.values.first { $0.mac.hasSuffix(link) }
            let d = DeviceRecord(kind: .recorder, mac: known?.mac ?? link, node: nil, name: known?.name ?? link)
            devices.append(d)
            streamed.insert(d.mac)
        }
    }
}

/// Feeds a capture log through a fleet on the log's own clock.
final class Replay {
    let log: CaptureLog
    let fleet: Fleet
    private(set) var t = 0.0
    private var next = 0
    private var nextTick = 0.0
    private static let start = Date()

    init(_ log: CaptureLog) {
        self.log = log
        let clock = Clock()
        fleet = Fleet(library: Library(network: log.network, devices: log.devices), libraryURL: nil, logDirectory: nil,
                      clock: { clock.t })
        self.clock = clock
        let stamp: () -> Date = { Replay.start.addingTimeInterval(clock.t) }
        fleet.log.dateNow = stamp
        for r in fleet.recorders {
            r.log.dateNow = stamp
            r.link = log.streamed.contains(r.id) ? .streaming : .relayed
        }
        for b in fleet.timecodes { b.log.dateNow = stamp; b.link = .relayed }
    }

    private final class Clock { var t = 0.0 }
    private let clock: Clock

    var duration: Double { log.notifications.last?.t ?? 0 }
    var finished: Bool { next >= log.notifications.count }

    /// Ingests everything up to log time `until`, ticking the fleet every half second.
    /// `each` runs after every tick.
    func advance(to until: Double, each: ((Double) -> Void)? = nil) {
        while next < log.notifications.count, log.notifications[next].t <= until {
            let n = log.notifications[next]
            while nextTick <= n.t {
                tick(at: nextTick, each)
            }
            clock.t = n.t
            t = n.t
            fleet.ingest(link: n.link, n.bytes, at: n.t)
            next += 1
        }
        while nextTick <= until { tick(at: nextTick, each) }
        clock.t = until
        t = until
    }

    private func tick(at time: Double, _ each: ((Double) -> Void)?) {
        clock.t = time
        fleet.tick()
        each?(time)
        nextTick += 0.5
    }
}
