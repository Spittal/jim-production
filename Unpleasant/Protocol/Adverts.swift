import Foundation

enum DeviceKind: String, Codable, CaseIterable {
    case recorder, timecode, light

    var sectionTitle: String {
        switch self {
        case .recorder: "Microphones"
        case .timecode: "Timecode"
        case .light: "Lighting"
        }
    }
}

enum Product: String, Codable {
    case pr2 = "PR-2", tc1 = "TC-1"

    var kind: DeviceKind { self == .tc1 ? .timecode : .recorder }
}

/// A Deity presence advert (`B0`): sent by units that are not linked to a controller.
/// `flag(2) B0 seq product(6) mac(6) node net(3) name(7) expand sum`.
struct DeityAdvert {
    let product: Product
    let mac: String
    /// 255 when unconfigured.
    let node: Int
    let network: NetworkID
    let name: String

    /// `m` is the advert's manufacturer data, company id first.
    init?(_ m: [UInt8]) {
        guard m.count >= 27, m[2] == 0xB0 else { return nil }
        switch m[4..<10].hex {
        case "DE0100000005": product = .pr2
        case "DE0100000001": product = .tc1
        default: return nil
        }
        mac = m[10..<16].hex
        node = Int(m[16])
        network = NetworkID(bytes: Array(m[17..<20]))
        name = String(decoding: m[20..<27], as: UTF8.self).trimmingCharacters(in: .whitespaces.union(.controlCharacters))
    }

    var isUnconfigured: Bool { network == .unconfigured }

    var macTail: [UInt8] { [UInt8](hex: String(mac.suffix(6)))! }
}

/// Neewer lights advertise by name: `NEEWER-RGB660 PRO`, `NW-20230112&<serial>`.
enum NeewerAdvert {
    static func isLight(name: String) -> Bool { name.hasPrefix("NEEWER") || name.hasPrefix("NW-") }
}
