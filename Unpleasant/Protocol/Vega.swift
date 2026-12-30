import Foundation

/// A Deity network's 3-byte id. Every unit advertises it in the clear; `FF FF FF` is unconfigured.
struct NetworkID: Hashable, Codable, CustomStringConvertible {
    let bytes: [UInt8]

    static let unconfigured = NetworkID(bytes: [0xFF, 0xFF, 0xFF])

    init(bytes: [UInt8]) {
        precondition(bytes.count == 3)
        self.bytes = bytes
    }

    init?(hex: String) {
        guard let b = [UInt8](hex: hex), b.count == 3 else { return nil }
        bytes = b
    }

    var description: String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }

    init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let id = NetworkID(hex: s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "network id must be 6 hex digits"))
        }
        self = id
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(bytes.hex)
    }
}

/// Frames for Deity's "Vega" protocol (the Sidus Audio app). Layouts, and which are confirmed
/// on hardware, are in docs/protocol/04-hardware-verification.md.
enum Vega {
    /// Read headers, `op<<7 | block<<3 | ack<<2 | area`. A write sets bit 7.
    enum Header: UInt8 {
        case general = 0x3C, general2 = 0x3D
        case recLive1 = 0x4C, recLive2 = 0x4D
        case tcLive = 0x54
        /// Card space and file count. (`64` file name and `65` folder exist; the app doesn't read them.)
        case file3 = 0x66
        case all = 0x7C

        var write: UInt8 { rawValue | 0x80 }
    }

    /// `A0 06 net sum`. Answered with `B8 07 net result sum`.
    static func identify(_ net: NetworkID) -> Data {
        let body: [UInt8] = [0xA0, 0x06] + net.bytes
        return Data(body + [body.checksum])
    }

    /// `A1 len net (mac(3) node)… sum`: puts an unconfigured unit on `net` as `node`.
    /// Firmware 2.0 ignores it from a unit that already has a network (session 10).
    /// See the safety rules in AGENTS.md before sending it.
    static func configure(_ net: NetworkID, macTail: [UInt8], node: Int) -> Data {
        precondition(macTail.count == 3 && (1...24).contains(node))
        let body: [UInt8] = [0xA1, 0x0A] + net.bytes + macTail + [UInt8(node)]
        return Data(body + [body.checksum])
    }

    static func read(_ header: Header, net: NetworkID, nodes: [Int]) -> Data {
        precondition(!nodes.isEmpty)
        return request(net: net, nodes: nodes, payload: [header.rawValue, 0xFF, 0xFF] + zeros(14))
    }

    /// Every id a frame can name.
    static let allNodes = Array(1...24)

    static func write(_ header: Header, mask: UInt16, data: [UInt8], net: NetworkID, nodes: [Int]) -> Data {
        precondition(data.count == 14)
        return request(net: net, nodes: nodes, payload: [header.write, UInt8(mask >> 8), UInt8(mask & 0xFF)] + data)
    }

    /// Record start or stop (RecLive1, mask `01 00`, status in data byte 10 bits 6-7).
    /// Single writes get lost on hardware: send it twice, about 300 ms apart.
    static func record(_ on: Bool, net: NetworkID, nodes: [Int]) -> Data {
        var d = zeros(14)
        if on { d[10] = 0x40 }
        return write(.recLive1, mask: 0x0100, data: d, net: net, nodes: nodes)
    }

    /// The unit's date and time (GENERAL, mask `08 00`), local time, whole seconds. Read back within
    /// 1 s on hardware (finding 50). Recorders only: the TC-1 has no clock.
    static func setClock(_ c: DeviceClock, net: NetworkID, nodes: [Int]) -> Data {
        write(.general, mask: 0x0800, data: c.encoded, net: net, nodes: nodes)
    }

    /// Set a unit's timecode (TcLive, mask `0C 00`): bytes 2-4 = flag bit, then H5 M6 S6 F6.
    /// Read back 2 frames later on hardware (finding 64).
    static func setTimecode(_ tc: Timecode, net: NetworkID, nodes: [Int]) -> Data {
        var d = zeros(14)
        let v = 1 | tc.hours << 1 | tc.minutes << 6 | tc.seconds << 12 | tc.frames << 18
        d[2] = UInt8(v & 0xFF); d[3] = UInt8(v >> 8 & 0xFF); d[4] = UInt8(v >> 16 & 0xFF)
        return write(.tcLive, mask: 0x0C00, data: d, net: net, nodes: nodes)
    }

    /// Sync All (TcLive, mask `18 08`): every addressed unit takes the timecode of the unit the
    /// frame enters through. Two phases, ready then real, each sent twice about 1.5 s apart
    /// (findings 33, 34, 69). Carries user bits.
    static func syncAll(real: Bool, userBits: [UInt8], net: NetworkID, nodes: [Int]) -> Data {
        precondition(userBits.count == 4)
        var d = zeros(14)
        d[1] = real ? 0x30 : 0x10
        d[2] = 0x01
        d.replaceSubrange(9..<13, with: userBits)
        return write(.tcLive, mask: 0x1808, data: d, net: net, nodes: nodes)
    }

    /// `A3 1B net bitmap payload(17) payloadSum frameSum`. Node n is bit n-1 of the big-endian bitmap.
    static func request(net: NetworkID, nodes: [Int], payload: [UInt8]) -> Data {
        precondition(payload.count == 17)
        precondition(nodes.allSatisfy { (1...24).contains($0) }, "nodes above 24 need the extended frame")
        let map = nodes.reduce(0) { $0 | 1 << ($1 - 1) }
        let body: [UInt8] = [0xA3, 0x1B] + net.bytes + [UInt8(map >> 16 & 0xFF), UInt8(map >> 8 & 0xFF), UInt8(map & 0xFF)]
            + payload + [payload.checksum]
        return Data(body + [body.checksum])
    }

    /// The REC_LIVE big-packet read on `7FCB`. Works while the unit streams audio; the reply
    /// then arrives on `FF03` behind an `AT+GATT=` prefix.
    static let bigLiveRead = bigPacket([0xA3, 0x03, 0x80])

    /// Monitor audio on or off, on `7FCB`. Audio arrives on `FF03`.
    static func audio(_ on: Bool) -> Data { bigPacket([0xA8, 0x04, on ? 1 : 0]) }

    static func bigPacket(_ head: [UInt8]) -> Data {
        var b = zeros(185)
        b.replaceSubrange(0..<head.count, with: head)
        b[184] = head.checksum
        return Data(b)
    }

    static func zeros(_ n: Int) -> [UInt8] { [UInt8](repeating: 0, count: n) }

    /// A frame and the characteristic it goes on: `FF02` (live, relayable) or `7FCB` (big packet,
    /// the unit's own link only).
    enum Packet: Equatable {
        case live(Data)
        case big(Data)

        var isBig: Bool { if case .big = self { true } else { false } }
        var data: Data { switch self { case .live(let d), .big(let d): d } }
    }

    /// Reads track 1's settings slot (`A3 02 82`, finding 102). Answered on `7FCB`.
    static let trackRead = bigPacket([0xA3, 0x02, 0x82])

    /// Writes track 1's slot with `mask` (big-endian, slot bytes 12-13) naming the field changed.
    /// Low cut and limiter on/off were confirmed by read-back (findings 103, 104).
    static func trackWrite(slot: [UInt8], mask: UInt16) -> Data {
        precondition(slot.count == 14)
        var b = zeros(185)
        b.replaceSubrange(0..<3, with: [0xA3, 0x82, 0x82])
        b[3] = 0x80 // track 1: 1 << 15, big-endian
        var s = slot
        s[12] = UInt8(mask >> 8); s[13] = UInt8(mask & 0xFF)
        b.replaceSubrange(11..<25, with: s)
        b[179] = 0x10 // one track, index 0
        b[184] = b[0..<184].checksum
        return Data(b)
    }

    /// Power off (GENERAL, mask `01 00`, byte 10 = `80`): the unit stops answering about 1.5 s
    /// later and must be switched on by hand (finding 68).
    static func powerOff(net: NetworkID, nodes: [Int]) -> Data {
        var d = zeros(14)
        d[10] = 0x80
        return write(.general, mask: 0x0100, data: d, net: net, nodes: nodes)
    }
}

