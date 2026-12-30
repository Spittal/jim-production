import Foundation

/// Little-endian bit fields across a byte array, the way the Deity structs are packed.
struct Bits {
    let bytes: [UInt8]

    init<C: Collection>(_ bytes: C) where C.Element == UInt8 { self.bytes = Array(bytes) }

    func get(_ start: Int, _ count: Int) -> Int {
        var value = 0
        for i in 0..<count {
            let bit = start + i
            if (bytes[bit / 8] >> UInt8(bit % 8)) & 1 == 1 { value |= 1 << i }
        }
        return value
    }
}

extension Collection where Element == UInt8 {
    var hex: String { map { String(format: "%02X", $0) }.joined() }
    /// Sum of the bytes, mod 256: every Deity checksum.
    var checksum: UInt8 { UInt8(truncatingIfNeeded: reduce(0) { $0 + Int($1) }) }
}

extension Array where Element == UInt8 {
    init?(hex: String) {
        let s = hex.filter { !$0.isWhitespace }
        guard s.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<j], radix: 16) else { return nil }
            out.append(b)
            i = j
        }
        self = out
    }
}
