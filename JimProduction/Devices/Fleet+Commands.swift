import Foundation

/// Commands to recorders and timecode boxes. Each goes through the unit's service (`PR2Service`,
/// `TC1Service`), which sends it, reads it back, tries again another way, and answers with one result
/// for every unit. Here is only what the app makes of that: what may be asked, what is shown meanwhile, and
/// what is said about how it ended.
extension Fleet {
    /// The services, once there is a network.
    var pr2: PR2Service? { library.network.map { PR2Service(network: $0, send: issue) } }
    var tc1: TC1Service? { library.network.map { TC1Service(network: $0, send: issue) } }
    func service(_ mac: String) -> (any DeityService)? { timecodeBox(mac) != nil ? tc1 : pr2 }
    func target(_ d: any DeityUnit) -> Target? { d.record.node.map { Target(mac: d.id, node: $0) } }

    private func issue(_ c: Command) {
        guard let transport else {
            for t in c.targets { c.done(t.mac, .notSent(replayText == nil ? "Bluetooth isn't running" : "this is a replay")) }
            return
        }
        transport.send(c)
    }

    // MARK: Recording

    func setRecording(_ r: Recorder, _ on: Bool, note: String = "") { setRecording([r], on, note: note) }

    /// Each unit is confirmed, or alarmed, on its own.
    private func setRecording(_ list: [Recorder], _ on: Bool, note: String) {
        guard let pr2 else { return }
        let targets = list.compactMap(target)
        for r in list where r.record.node == nil { r.raise("\(on ? "Start" : "Stop") not sent: its node id isn't known. Use the button on the unit") }
        for r in list where r.record.node != nil {
            r.pending = PendingRecord(recording: on)
            r.log.command((on ? "Start recording" : "Stop recording") + note)
        }
        pr2.record(on, on: targets) { [weak self] mac, result in
            // The status that proves it has already cleared `pending` and been logged (`Recorder.apply`).
            guard let r = self?.recorder(mac), r.pending?.recording == on, result != .replaced else { return }
            r.pending = nil
            let what = on ? "Start" : "Stop"
            switch result {
            case .confirmed: r.log.command("\(what) confirmed by the unit")
            case .refused(let error): r.raise("\(what) refused by the unit: error \(error)")
            case .notSent(let why): r.raise("\(what) not sent: \(why)")
            case .unconfirmed: r.raise("\(what) not confirmed by the unit after 8 s")
            case .replaced: break
            }
        }
    }

    /// The microphones Record All would start: not recording, not already being commanded. One with no
    /// node id is among them, so that it raises an alarm rather than being left out in silence.
    var startable: [Recorder] {
        recorders.filter { $0.pending == nil && $0.status?.state != .recording }
    }

    /// The microphones Stop All would stop.
    var stoppable: [Recorder] {
        recorders.filter { $0.pending == nil && $0.status?.state == .recording }
    }

    /// Record All and Stop All: one frame naming them all (one command each took 21 s for 14 units,
    /// session 21); any that don't show it are sent to again by themselves.
    func setRecordingAll(_ on: Bool) {
        let targets = on ? startable : stoppable
        guard !targets.isEmpty else { return }
        log.command("\(on ? "Record All" : "Stop All"): \(targets.map(\.name).joined(separator: ", "))")
        setRecording(targets, on, note: on ? " (Record All)" : " (Stop All)")
    }

    /// Devices of a kind in alarm now: recorders by the health rules, timecode boxes gone silent.
    func alarmCount(_ kind: DeviceKind) -> Int {
        let t = now()
        switch kind {
        case .recorder: return recorders.filter { $0.health(now: t).severity == .alarm }.count
        case .timecode: return timecodes.filter { TimecodeBox.severity(age: $0.age(now: t)) == .alarm }.count
        case .light: return 0
        }
    }

    /// "4 of 6 recording · 1 alarm", judged by the health rules (verified recording only).
    func recordingSummary() -> String {
        let t = now()
        let h = recorders.map { $0.health(now: t) }
        let rec = h.filter { $0.verdict == .recording }.count
        let alarms = h.filter { $0.severity == .alarm }.count
        var text = "\(rec) of \(recorders.count) recording"
        if alarms > 0 { text += " · \(alarms) alarm\(alarms == 1 ? "" : "s")" }
        return text
    }

    // MARK: Settings

    /// Why `key` can't be changed on `mac` now, or nil.
    func cannotChange(_ key: SettingKey, on mac: String) -> String? {
        guard let d = unit(mac), d.record.node != nil else { return "No node id" }
        if let r = d as? Recorder {
            if !key.allowedWhileRecording, r.status?.state == .recording || r.pending != nil { return "Not during a take" }
        }
        if d.reading(key) == nil { return "Not read yet" }
        if !d.link.canBeAsked { return "Not reachable" }
        return nil
    }

    /// Sends one setting. Confirmed, or reported as not applied, in the unit's log.
    func change(_ setting: UnitSetting, on mac: String) {
        guard let d = unit(mac), let target = target(d), let service = service(mac) else { return }
        let key = setting.key, want = setting.expected
        if let why = cannotChange(key, on: mac) {
            d.log.warning("\(key.label) not changed: \(why.lowercased())")
            return
        }
        guard d.reading(key) != want else { return }
        d.pendingSettings[key] = PendingSetting(want: want)
        d.log.command("Setting \(key.label.lowercased()) to \(want) (was \(d.reading(key) ?? "unknown"))")
        service.change(setting, on: target) { [weak self] mac, result in
            // The reading that proves it has already cleared it and been logged (`DeityUnit`).
            guard let d = self?.unit(mac), d.pendingSettings[key]?.want == want, result != .replaced else { return }
            d.pendingSettings[key] = nil
            switch result {
            case .confirmed: d.log.command("\(key.label) confirmed by the unit: \(want)")
            case .refused(let error): d.log.warning("\(key.label) refused by the unit: error \(error)\(error == 2002 ? " (not allowed during a take)" : "")")
            case .notSent(let why): d.log.warning("\(key.label) not changed: \(why)")
            case .unconfirmed(let acked):
                let shows = d.reading(key).map { "it still reads \($0)" } ?? "no read-back arrived"
                d.log.warning("\(key.label) not confirmed: asked for \(want), \(shows)." + (acked ? " The unit got it, and ignores values it doesn't support." : ""))
            case .replaced: break
            }
        }
    }

    /// Switches a unit off (finding 68). It has to be switched on again by hand.
    func turnOff(_ mac: String) {
        guard let d = unit(mac), let target = target(d), let service = service(mac) else { return }
        if let r = d as? Recorder, r.status?.state == .recording || r.pending != nil { return }
        d.log.command("Turning off. It has to be switched on again on the unit")
        service.turnOff(target) { [weak d] _, result in
            switch result {
            case .confirmed: d?.log.command("Turned off")
            case .refused(let error): d?.log.warning("Not turned off: the unit refused, error \(error)")
            case .notSent(let why): d?.log.warning("Not turned off: \(why)")
            case .unconfirmed: d?.log.warning("Not turned off: the unit still answers")
            case .replaced: break
            }
        }
    }

    // MARK: Reading again

    /// Reads one recorder's settings again, low cut and limiter included, over a link of its own.
    func refresh(_ r: Recorder) {
        guard let target = target(r) else { return }
        refresh([target], track: true)
    }

    /// Recorders a refresh can reach. Timecode boxes have nothing more to read.
    var refreshable: [Recorder] { recorders.filter { $0.record.node != nil && $0.link.canBeAsked } }

    /// Reads every recorder's settings again through the mesh: all but low cut and limiter, which would
    /// take a link to each.
    func refreshAll() {
        let list = refreshable
        guard !list.isEmpty else { return }
        log.command("Reading settings again on \(list.map(\.name).joined(separator: ", "))")
        refresh(list.compactMap(target), track: false)
    }

    private func refresh(_ targets: [Target], track: Bool) {
        for t in targets { unit(t.mac)?.log.command("Reading settings again") }
        pr2?.refresh(targets, track: track) { [weak self] mac, result in
            guard let log = self?.unit(mac)?.log else { return }
            switch result {
            case .confirmed: log.info("Settings read again")
            case .notSent(let why): log.warning("Settings not read again: \(why)")
            case .unconfirmed, .refused: log.warning("Settings not all read again: some reads weren't answered")
            case .replaced: break
            }
        }
    }

    // MARK: Clocks

    /// Recorders whose date and time Set All Clocks would set (timecode boxes have no clock).
    var clockTargets: [Recorder] { recorders.filter { $0.record.node != nil } }

    /// One recorder's date and time to the Mac's, then read back.
    func setClock(_ r: Recorder) {
        guard r.record.node != nil, r.status?.state != .recording, r.pending?.recording != true else { return }
        setClocks([r])
    }

    func setAllClocks() {
        guard timecodeChecks().rolling.isEmpty else { return }
        log.command("Set All Clocks to the Mac's: \(clockTargets.map(\.name).joined(separator: ", "))")
        setClocks(clockTargets)
    }

    private func setClocks(_ list: [Recorder]) {
        for r in list { r.log.command("Setting date and time to the Mac's") }
        pr2?.setClock(on: list.compactMap(target)) { [weak self] mac, result in
            guard let log = self?.unit(mac)?.log else { return }
            switch result {
            case .confirmed: log.command("Date and time confirmed by the unit")
            case .refused(let error): log.warning("Date and time refused by the unit: error \(error)")
            case .notSent(let why): log.warning("Date and time not set: \(why)")
            case .unconfirmed: log.warning("Date and time not confirmed by the unit")
            case .replaced: break
            }
        }
    }
}
