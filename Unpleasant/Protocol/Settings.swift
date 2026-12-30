import Foundation

/// The settings the app can change on a unit. Every one was written and read back on hardware in
/// session 9 (findings 50-67) or session 13 (findings 103-104); the rest of the Sidus feature set
/// was refused, ignored or missing on firmware 2.0 (findings 70-75, 101, 105-106).
enum SettingKey: String, CaseIterable, Hashable {
    case name, gain, monitorVolume, colour, recordMode, inputMode, outputMode, channels, bitDepth
    case lowCut, limiter, batteryType, standby, language, timecodeMode, userBits, findMe

    var label: String {
        switch self {
        case .name: "Name"
        case .gain: "Gain"
        case .monitorVolume: "Headphone volume"
        case .colour: "Colour"
        case .recordMode: "Record mode"
        case .inputMode: "Input"
        case .outputMode: "Output"
        case .channels: "Channels"
        case .bitDepth: "Bit depth"
        case .lowCut: "Low cut"
        case .limiter: "Limiter"
        case .batteryType: "Battery type"
        case .standby: "Standby"
        case .language: "Language"
        case .timecodeMode: "Timecode mode"
        case .userBits: "User bits"
        case .findMe: "Find-me flag"
        }
    }

    /// Settings the TC-1 has taken (findings 51, 67; user bits by the Sync All that carries them).
    /// Its output and sync modes were acked and not applied (finding 75), so they aren't offered.
    static let timecodeBox: [SettingKey] = [.name, .userBits, .findMe]

    /// Allowed during a take. Gain was accepted mid-take (finding 53); name and bit depth were
    /// refused (finding 73) and the rest weren't tried, so they wait until the unit is stopped.
    var allowedWhileRecording: Bool { self == .gain || self == .monitorVolume }

    /// The block a change is confirmed from. Track settings come back in the track block.
    var readBack: Vega.Header? {
        switch self {
        case .name, .batteryType, .timecodeMode: .general2
        case .gain, .monitorVolume, .channels, .bitDepth: .recLive2
        case .colour, .recordMode, .inputMode, .outputMode: .recLive1
        case .standby, .language: .general
        case .userBits, .findMe: .tcLive
        case .lowCut, .limiter: nil
        }
    }
}

/// A choice for a setting: the value on the wire and what to call it.
struct SettingOption: Hashable, Identifiable {
    let value: Int
    let text: String
    var id: Int { value }
}

enum SettingOptions {
    static let colour = options(["Red", "Orange", "Yellow", "Green", "Cyan", "Blue", "Purple", "Pink"])
    static let recordMode = options(["Always", "Manual", "Sync Rec"])
    /// Line and Mic are the two values tried (finding 57). The plug-in power modes in the Sidus
    /// enum weren't, so they aren't offered.
    static let inputMode = options(["Line", "Mic"])
    static let inputModeAll = options(["Line", "Mic", "Mic 3 V", "5 V", "12 V", "24 V", "36 V", "48 V"])
    static let outputMode = options(["Mute", "Headphones", "LTC 3 V", "Line out", "Audio timecode"])
    static let channels = options(["Stereo", "Mono"])
    /// The capability block lists 24-bit and 32-bit float only (session 9).
    static let bitDepth = [SettingOption(value: 2, text: "24-bit"), SettingOption(value: 4, text: "32-bit float")]
    static let bitDepthAll = options(["8-bit", "16-bit", "24-bit", "32-bit", "32-bit float"])
    static let batteryType = options(["Deity", "Alkaline", "Lithium", "NiMH"])
    static let standby = options(["Never", "15 s", "30 s", "1 min", "2 min", "5 min", "15 min", "30 min", "60 min", "Dim"])
    /// The capability block lists languages 0 and 2 (session 9). Names from the Sidus enum.
    static let language = [SettingOption(value: 0, text: "Chinese"), SettingOption(value: 2, text: "English")]
    static let languageAll = options(["Chinese", "Chinese (Traditional)", "English", "Japanese", "French", "Russian", "German", "Spanish"])
    /// Sidus calls both 4 and 5 "Rec Run". Off, Once and Rec Run weren't tried.
    static let timecodeMode = options(["Off", "Auto", "Once", "Free run", "Rec run"])
    static let timecodeModeAll = options(["Off", "Auto", "Once", "Free run", "Rec run (start)", "Rec run (end)"])
    /// 75 and 100 Hz were set and read back (finding 103); 150 is in the Sidus enum. No "off": it
    /// isn't known whether that's a frequency of 0 or the on bit.
    static let lowCut = [75, 100, 150].map { SettingOption(value: $0, text: "\($0) Hz") }
    /// 3 dB steps; 36 is the top (finding 53). −3 was accepted; lower wasn't tried.
    static let gain = Array(stride(from: -3, through: 36, by: 3))
    static let monitorVolume = 0...20

    static func text(_ list: [SettingOption], _ value: Int) -> String {
        list.first { $0.value == value }?.text ?? "value \(value)"
    }

    private static func options(_ names: [String]) -> [SettingOption] {
        names.enumerated().map { SettingOption(value: $0.offset, text: $0.element) }
    }
}

/// A change to send. Builds the frame from hardware-confirmed layouts.
enum UnitSetting: Equatable {
    case name(String)
    /// Left and right together (mask `00 50`): the cards show one gain.
    case gain(Int)
    case monitorVolume(Int)
    case colour(Int)
    case recordMode(Int)
    case inputMode(Int)
    case outputMode(Int)
    case channels(Int)
    case bitDepth(Int)
    case batteryType(Int)
    case standby(Int)
    case language(Int)
    case timecodeMode(Int)
    case userBits([UInt8])
    case findMe(Bool)
    /// Track settings are written as the whole track slot with one field changed, so they need the
    /// slot as last read.
    case lowCut(Int, current: TrackSettings)
    case limiter(Bool, current: TrackSettings)

    var key: SettingKey {
        switch self {
        case .name: .name
        case .gain: .gain
        case .monitorVolume: .monitorVolume
        case .colour: .colour
        case .recordMode: .recordMode
        case .inputMode: .inputMode
        case .outputMode: .outputMode
        case .channels: .channels
        case .bitDepth: .bitDepth
        case .batteryType: .batteryType
        case .standby: .standby
        case .language: .language
        case .timecodeMode: .timecodeMode
        case .userBits: .userBits
        case .findMe: .findMe
        case .lowCut: .lowCut
        case .limiter: .limiter
        }
    }

    /// How the unit should read once applied: compared with `Recorder.reading(_:)`.
    var expected: String {
        switch self {
        case .name(let s): Self.padded(s).trimmingCharacters(in: .whitespaces)
        case .gain(let g): "\(g) dB"
        case .monitorVolume(let v): "\(v)"
        case .colour(let v): SettingOptions.text(SettingOptions.colour, v)
        case .recordMode(let v): SettingOptions.text(SettingOptions.recordMode, v)
        case .inputMode(let v): SettingOptions.text(SettingOptions.inputModeAll, v)
        case .outputMode(let v): SettingOptions.text(SettingOptions.outputMode, v)
        case .channels(let v): SettingOptions.text(SettingOptions.channels, v)
        case .bitDepth(let v): SettingOptions.text(SettingOptions.bitDepthAll, v)
        case .batteryType(let v): SettingOptions.text(SettingOptions.batteryType, v)
        case .standby(let v): SettingOptions.text(SettingOptions.standby, v)
        case .language(let v): SettingOptions.text(SettingOptions.languageAll, v)
        case .timecodeMode(let v): SettingOptions.text(SettingOptions.timecodeModeAll, v)
        case .userBits(let b): b.map { String(format: "%02X", $0) }.joined(separator: ":")
        case .findMe(let on): on ? "On" : "Off"
        case .lowCut(let hz, _): "\(hz) Hz"
        case .limiter(let on, _): on ? "On" : "Off"
        }
    }

    /// The frame for `node`. Track settings go on the big-packet characteristic, over the unit's own link.
    func packet(net: NetworkID, node: Int) -> Vega.Packet {
        var d = Vega.zeros(14)
        let header: Vega.Header, mask: UInt16
        switch self {
        case .name(let s):
            d.replaceSubrange(0..<7, with: Array(Self.padded(s).utf8))
            (header, mask) = (.general2, 0x8000)
        case .gain(let g):
            d[5] = Self.signMagnitude(g); d[7] = Self.signMagnitude(g)
            (header, mask) = (.recLive2, 0x0050)
        case .monitorVolume(let v):
            d[6] = Self.signMagnitude(v)
            (header, mask) = (.recLive2, 0x0020)
        case .colour(let v):
            d[11] = UInt8(v & 7) << 2
            (header, mask) = (.recLive1, 0x0040)
        case .recordMode(let v):
            d[11] = UInt8(v & 3) << 5
            (header, mask) = (.recLive1, 0x0020)
        case .inputMode(let v):
            // Byte 11 bit 7 is the input type: 0, analog.
            d[12] = UInt8(v & 7)
            (header, mask) = (.recLive1, 0x0008)
        case .outputMode(let v):
            // Byte 12 bit 3 is the output type: 0, analog.
            d[12] = UInt8(v & 7) << 4
            (header, mask) = (.recLive1, 0x0002)
        case .channels(let v):
            d[1] = UInt8(v & 0xF) << 4
            (header, mask) = (.recLive2, 0x1000)
        case .bitDepth(let v):
            d[0] = UInt8(v & 0xF) << 4
            (header, mask) = (.recLive2, 0x4000)
        case .batteryType(let v):
            d[10] = UInt8(v & 7) << 5
            (header, mask) = (.general2, 0x0040)
        case .standby(let v):
            d[10] = UInt8(v & 0xF)
            (header, mask) = (.general, 0x0400)
        case .language(let v):
            d[5] = UInt8(v & 7)
            (header, mask) = (.general, 0x4000)
        case .timecodeMode(let v):
            d[9] = UInt8(v & 0xF) << 4
            (header, mask) = (.general2, 0x0200)
        case .userBits(let b):
            precondition(b.count == 4)
            d.replaceSubrange(9..<13, with: b)
            (header, mask) = (.tcLive, 0x0008)
        case .findMe(let on):
            d[13] = on ? 0x04 : 0x00
            (header, mask) = (.tcLive, 0x0002)
        case .lowCut(let hz, let t):
            var slot = t.slot
            slot[7] = UInt8(hz)
            return .big(Vega.trackWrite(slot: slot, mask: 0x0040))
        case .limiter(let on, let t):
            var slot = t.slot
            slot[3] = on ? slot[3] | 0x40 : slot[3] & ~0x40
            return .big(Vega.trackWrite(slot: slot, mask: 0x0400))
        }
        return .live(Vega.write(header, mask: mask, data: d, net: net, nodes: [node]))
    }

    /// The read that confirms it: the live block it lives in, or the track block on the unit's own link.
    func readBack(net: NetworkID, node: Int) -> Vega.Packet {
        key.readBack.map { .live(Vega.read($0, net: net, nodes: [node])) } ?? .big(Vega.trackRead)
    }

    /// Unit names are 7 ASCII characters, space padded.
    static func padded(_ s: String) -> String {
        let ascii = String(s.unicodeScalars.filter { $0.isASCII && $0.value >= 0x20 && $0.value < 0x7F }.map(Character.init))
        return String((ascii + "       ").prefix(7))
    }

    private static func signMagnitude(_ v: Int) -> UInt8 { v < 0 ? 0x80 | UInt8(min(-v, 0x7F)) : UInt8(min(v, 0x7F)) }
}
