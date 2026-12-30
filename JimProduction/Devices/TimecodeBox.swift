import Foundation

/// A TC-1. Read once a minute through the mesh (owner, 29 Dec 2026), and about once a second only
/// while its timecode is being measured: at launch, after a sync, or when its timecode jumps.
@Observable
final class TimecodeBox: Identifiable {
    var record: DeviceRecord
    let log: DeviceLog
    var link = LinkPhase.notSeen
    var status: TimecodeStatus?
    var statusAt: Double?
    var unit: UnitInfo?
    var versions: UnitVersions?
    /// Setting changes sent and not yet read back.
    var pendingSettings: [SettingKey: PendingSetting] = [:]
    @ObservationIgnored var timecode = OffsetTracker()
    @ObservationIgnored let timecodeRoll = TimecodeRoll(freshFor: TimecodeBox.staleAfter)
    /// Told when a reading arrives and there aren't yet enough close ones to measure its timecode.
    @ObservationIgnored var onMeasuring: (() -> Void)?
    /// Told about anything the operator must see now (the fleet raises an alert).
    @ObservationIgnored var onUrgent: ((String) -> Void)?

    /// Read once a minute, so two readings in a row have to be missed before it is worth saying.
    static let staleAfter = 150.0
    static let lostAfter = 300.0
    /// A reading this far from what the earlier ones predict means the box's timecode was changed.
    /// Relayed readings arrive a little late, never early, and by less than this.
    static let jump = OffsetTracker.stray

    var id: String { record.mac }
    var name: String { record.name }
    var frameRate: FrameRate? { status?.frameRate }
    var timecodeOffset: Double? { timecode.offset(frameRate) }

    init(_ record: DeviceRecord, logDirectory: URL?) {
        self.record = record
        log = DeviceLog(mac: record.mac, name: record.name, directory: logDirectory)
    }

    /// A read reply. Name and settings are checked by `DeityUnit.receive`.
    func apply(_ r: NodeReply, at t: Double) {
        switch Vega.Header(rawValue: r.kind) {
        case .tcLive: apply(status: TimecodeStatus(tcLive: r.data), at: t)
        case .general2: apply(unit: UnitInfo(general2: r.data))
        case .general: apply(versions: UnitVersions(general: r.data))
        default: break
        }
    }

    func apply(status s: TimecodeStatus, at t: Double) {
        if let old = status {
            if old.frameRateText != s.frameRateText { log.alarm("Frame rate changed on the unit: \(old.frameRateText) to \(s.frameRateText)") }
        } else {
            log.info("First status: \(s.timecode.text) at \(s.frameRateText), battery \(s.batteryBars)/5")
        }
        // The old readings would hide a change for half an hour at one a minute: start again.
        if let rate = s.frameRate, let offset = timecodeOffset {
            let moved = rate.shortest(s.timecode.seconds(rate) - t - offset)
            if abs(moved) > Self.jump {
                log.info(String(format: "Timecode is %+.1f s from where it was heading: measuring it again", moved))
                timecode.reset()
            }
        }
        let moving = status?.timecode != s.timecode
        status = s
        statusAt = t
        timecode.add(s.timecode, at: t, rate: s.frameRate)
        if moving, s.frameRate != nil, timecodeOffset == nil { onMeasuring?() }
        timecodeRoll.add(s.timecode, at: t)
    }

    func apply(unit u: UnitInfo) {
        if unit == nil { log.info("Unit: \(u.name)") }
        unit = u
    }

    static func severity(age: Double?) -> Health.Severity {
        guard let age else { return .ok }
        return age > lostAfter ? .alarm : age > staleAfter ? .warning : .ok
    }

    func age(now: Double) -> Double? { statusAt.map { now - $0 } }

    func raise(_ text: String) {
        log.alarm(text)
        onUrgent?(text)
    }
}

/// A Neewer panel. Neewer lights can't report brightness or colour temperature
/// (docs/protocol/05-neewer.md), so `state` is what this app last asked for, never a reading.
/// They can say whether they're on: `reportedOn`.
@Observable
final class Light: Identifiable {
    var record: DeviceRecord
    let log: DeviceLog
    var link = LinkPhase.notSeen
    var rssi: Int?
    var seenAt: Double?
    /// From the advert name, or given for a simulated light. Unknown models are never sent commands.
    var model: LightModel?
    /// What we last asked for. Kept through a lost link and between launches (`LookFile`), and sent
    /// again whenever the light links. nil until it has been set here.
    var state: LightState?
    /// The last state whose final frame went out (twice). Behind `state` while a change is being sent.
    var delivered: LightState?
    /// Power as the light itself last reported it, and when.
    var reportedOn: Bool?
    var reportedAt: Double?
    /// What a mock panel shows, read back from the frames it was sent (`--fake-lights` only).
    var mockShows: LightState?
    /// A mock (`MockLights`): in memory only, not saved, never given to the radio.
    let simulated: Bool

    var id: String { record.mac }
    var name: String { record.name }

    /// Its link is up and its command characteristic found.
    var ready: Bool { link == .polling }
    /// Can be sent commands now.
    var controllable: Bool { ready && model != nil }

    init(_ record: DeviceRecord, logDirectory: URL?, model: LightModel? = nil, simulated: Bool = false) {
        self.record = record
        self.model = model ?? record.model
        self.simulated = simulated
        log = DeviceLog(mac: record.mac, name: record.name, directory: logDirectory)
    }
}
