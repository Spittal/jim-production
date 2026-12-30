import Foundation

/// A device the operator has added. Saved in `Devices.json`.
struct DeviceRecord: Codable, Hashable, Identifiable {
    var kind: DeviceKind
    /// 12 hex digits, or for a light the CoreBluetooth identifier (Neewer adverts carry no MAC).
    /// A log replay that only saw a reply's 3-byte MAC tail uses those 6 digits.
    var mac: String
    /// Node id on the Deity network; nil for lights.
    var node: Int?
    var name: String
    /// A light's model, from its advertised name; nil for Deity units and unrecognised lights.
    var model: LightModel? = nil

    var id: String { mac }

    func matches(macTail: [UInt8]) -> Bool { mac.hasSuffix(macTail.hex) }
}

/// The saved device list: `~/Library/Application Support/unpleasant-production/Devices.json`.
/// A bad file is reported and left alone, never overwritten or migrated.
struct Library: Codable {
    /// The Deity network every recorder and timecode box is on. Set by the first one added.
    var network: NetworkID?
    var devices: [DeviceRecord] = []
    /// MAC of the recorder or timecode box whose timecode the others are compared with (owner, 29 Dec
    /// 2026). nil until one is chosen: nothing is then shown as matched.
    var timecodeReference: String?

    static var url: URL {
        URL.applicationSupportDirectory.appending(path: "unpleasant-production/Devices.json")
    }

    /// nil when there is no file yet.
    static func load(from url: URL = url) throws -> Library? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(Library.self, from: Data(contentsOf: url))
    }

    func save(to url: URL = url) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
