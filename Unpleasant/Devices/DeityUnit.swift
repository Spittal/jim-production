import Foundation

/// A setting sent and not yet seen on the unit.
struct PendingSetting: Equatable {
    /// How the unit should read once it has applied it.
    let want: String
    /// Expected as a side effect until then (Sync All's user bits): not reported if it doesn't show.
    /// Any other ends with its command's result.
    var quietUntil: Double?
    var quiet: Bool { quietUntil != nil }
}

/// A recorder or timecode box: a unit on the Deity network. Replies, write acks and setting
/// confirmation work the same for both; each kind decodes its own blocks in `apply(_:at:)`.
/// Each change is confirmed by reading it back; a change nobody commanded raises an alarm (AGENTS.md).
protocol DeityUnit: AnyObject {
    var id: String { get }
    var name: String { get }
    var record: DeviceRecord { get set }
    var log: DeviceLog { get }
    var link: LinkPhase { get set }
    var pendingSettings: [SettingKey: PendingSetting] { get set }
    /// Firmware and hardware, as last read.
    var versions: UnitVersions? { get set }
    /// The setting as last read from the unit, in words; nil until read.
    func reading(_ key: SettingKey) -> String?
    /// An alarm the operator must see now.
    func raise(_ text: String)
    /// A read reply's block (not a write ack).
    func apply(_ reply: NodeReply, at t: Double)
}

extension DeityUnit {
    /// One reply from this unit, direct or relayed.
    func receive(_ r: NodeReply, at t: Double) {
        if link == .notSeen { link = .relayed }
        let header = Vega.Header(rawValue: r.kind)
        let name = header.map { "\($0)" } ?? String(format: "%02X", r.kind)
        if r.isWriteAck {
            // What it means for the command is the engine's to say.
            log.info(r.error == 0 ? "Unit acknowledged \(name) write" : "Unit answered a \(name) write with error \(r.error)")
            return
        }
        if r.error != 0 { log.warning("Unit returned error \(r.error) for \(name)") }
        checkingSettings { apply(r, at: t) }
    }

    /// Applies new data, then confirms pending changes and alarms on any change this app didn't send.
    func checkingSettings(_ apply: () -> Void) {
        let before = readings()
        apply()
        settingsChanged(from: before)
    }

    private func readings() -> [SettingKey: String] {
        var r: [SettingKey: String] = [:]
        for k in SettingKey.allCases { if let v = reading(k) { r[k] = v } }
        return r
    }

    private func settingsChanged(from before: [SettingKey: String]) {
        for k in SettingKey.allCases {
            guard let now = reading(k) else { continue }
            if let p = pendingSettings[k] {
                if now == p.want {
                    log.command("\(k.label) confirmed by the unit: \(now)")
                    pendingSettings[k] = nil
                }
                // Otherwise an older value, or a read from before the write landed: wait.
                continue
            }
            guard let old = before[k], old != now else { continue }
            raise("\(k.label) changed on the unit from \(old) to \(now), not from this app")
        }
    }

    func apply(versions v: UnitVersions?) {
        guard let v, v != versions else { return }
        if let old = versions?.firmware, old != v.firmware {
            log.info("Firmware changed from \(old) to \(v.firmware)")
        } else if versions == nil {
            log.info("Firmware \(v.firmware), hardware \(v.hardware), Bluetooth \(v.bluetooth)")
        }
        versions = v
    }

    /// Side effects that never showed are no longer expected.
    func expireSettings(now t: Double) {
        for (k, p) in pendingSettings { if let until = p.quietUntil, t > until { pendingSettings[k] = nil } }
    }
}

extension Recorder: DeityUnit {
    func reading(_ key: SettingKey) -> String? {
        var r = UnitReadings()
        r.unit = unit
        r.settings = settings
        r.modes = modes
        r.general = general
        r.track = track
        r.timecodeStatus = timecodeStatus
        r.gain = gain
        return r.text(key)
    }
}

extension TimecodeBox: DeityUnit {
    func reading(_ key: SettingKey) -> String? {
        guard SettingKey.timecodeBox.contains(key) else { return nil }
        var r = UnitReadings()
        r.unit = unit
        r.timecodeStatus = status
        return r.text(key)
    }
}
