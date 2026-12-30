import Foundation

/// The decoded blocks a unit's settings are read from: everything last read from a unit, or one
/// reply on its own. The one place that says how each setting reads.
struct UnitReadings {
    var unit: UnitInfo?
    var settings: RecorderSettings?
    var modes: RecorderModes?
    var general: GeneralInfo?
    var track: TrackSettings?
    var timecodeStatus: TimecodeStatus?
    var gain: Int?

    var clock: DeviceClock?
    /// The recorder's status, or a box's timecode.
    var status: RecorderStatus?
    var timecode: Timecode? { status?.timecode ?? timecodeStatus?.timecode }
    var state: RecordState? { status?.state }

    init() {}

    /// What one reply says.
    init(_ incoming: Incoming) {
        switch incoming {
        case .reply(let r) where !r.isWriteAck && r.error == 0:
            switch Vega.Header(rawValue: r.kind) {
            case .recLive1:
                status = RecorderStatus(recLive1: r.data)
                modes = RecorderModes(recLive1: r.data)
            case .recLive2:
                settings = RecorderSettings(recLive2: r.data)
                gain = settings?.gainL
            case .general2: unit = UnitInfo(general2: r.data)
            case .general:
                general = GeneralInfo(general: r.data)
                clock = DeviceClock(general: r.data)
            case .tcLive: timecodeStatus = TimecodeStatus(tcLive: r.data)
            default: break
            }
        case .live(let big):
            status = big.status
            gain = big.gainL
        case .track(let t): track = t
        default: break
        }
    }

    /// The setting in words; nil if these blocks don't say.
    func text(_ key: SettingKey) -> String? {
        switch key {
        case .name: unit?.name
        case .gain: gain.map { "\($0) dB" }
        case .monitorVolume: settings.map { "\($0.monitor)" }
        case .colour: modes.map { SettingOptions.text(SettingOptions.colour, $0.colour) }
        case .recordMode: modes.map { SettingOptions.text(SettingOptions.recordMode, $0.recordMode) }
        case .inputMode: modes.map { SettingOptions.text(SettingOptions.inputModeAll, $0.inputMode) }
        case .outputMode: modes.map { SettingOptions.text(SettingOptions.outputMode, $0.outputMode) }
        case .channels: settings.map { SettingOptions.text(SettingOptions.channels, $0.channels) }
        case .bitDepth: settings.map { SettingOptions.text(SettingOptions.bitDepthAll, $0.bitDepth) }
        case .lowCut: track.map { "\($0.lowCutHz) Hz" }
        case .limiter: track.map { $0.limiterOn ? "On" : "Off" }
        case .batteryType: unit.map { SettingOptions.text(SettingOptions.batteryType, $0.batteryType) }
        case .standby: general.map { SettingOptions.text(SettingOptions.standby, $0.standby) }
        case .language: general.map { SettingOptions.text(SettingOptions.languageAll, $0.language) }
        case .timecodeMode: unit.map { SettingOptions.text(SettingOptions.timecodeModeAll, $0.timecodeMode) }
        case .userBits: timecodeStatus?.userBitsText
        case .findMe: timecodeStatus.map { $0.findMe ? "On" : "Off" }
        }
    }
}
