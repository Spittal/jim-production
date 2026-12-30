import SwiftUI

/// A setting's label: its name, then what's happening to it or why it can't change now.
private struct SettingLabel: View {
    let key: SettingKey
    let mac: String
    var note: String?
    @Environment(Fleet.self) private var fleet

    var body: some View {
        Text(key.label)
        if let p = fleet.unit(mac)?.pendingSettings[key], !p.quiet {
            Text("Setting to \(p.want)…").foregroundStyle(Theme.accent)
        } else if let why = fleet.cannotChange(key, on: mac) {
            Text(why)
        } else if let note {
            Text(note)
        }
    }
}

/// Whether a control can be used now: nothing in flight and nothing in the way.
private func editable(_ fleet: Fleet, _ key: SettingKey, _ mac: String) -> Bool {
    fleet.cannotChange(key, on: mac) == nil && fleet.unit(mac)?.pendingSettings[key] == nil
}

/// A setting with a fixed list of values. Choosing one sends it and shows it at once (owner, 29 Dec
/// 2026), marked as being set; if the unit doesn't read it back, its own value returns.
struct SettingPicker: View {
    let mac: String
    let key: SettingKey
    let options: [SettingOption]
    let current: Int?
    var note: String?
    let make: (Int) -> UnitSetting
    @Environment(Fleet.self) private var fleet
    @State private var asked: Int?

    var body: some View {
        let current = fleet.unit(mac)?.pendingSettings[key] != nil ? asked ?? current : current
        // A value the unit reports that we don't offer still shows as itself.
        let list = current.map { c in options.contains { $0.value == c } ? options : options + [SettingOption(value: c, text: "Value \(c)")] } ?? options
        Picker(selection: Binding(get: { current ?? Int.min }, set: { asked = $0; fleet.change(make($0), on: mac) })) {
            if current == nil { Text("–").tag(Int.min) }
            ForEach(list) { Text($0.text).tag($0.value) }
        } label: {
            SettingLabel(key: key, mac: mac, note: note)
        }
        .disabled(!editable(fleet, key, mac))
    }
}

struct SettingToggle: View {
    let mac: String
    let key: SettingKey
    let isOn: Bool?
    var note: String?
    let make: (Bool) -> UnitSetting
    @Environment(Fleet.self) private var fleet
    @State private var asked: Bool?

    var body: some View {
        let shown = fleet.unit(mac)?.pendingSettings[key] != nil ? asked ?? isOn : isOn
        Toggle(isOn: Binding(get: { shown ?? false }, set: { asked = $0; fleet.change(make($0), on: mac) })) {
            SettingLabel(key: key, mac: mac, note: note)
        }
        .disabled(!editable(fleet, key, mac) || isOn == nil)
    }
}

/// Typed text, sent with Set or Return. The buttons show while it differs from what the unit says,
/// so a change not yet sent can't pass for the unit's own value. Escape puts it back.
struct SettingText: View {
    let mac: String
    let key: SettingKey
    let current: String?
    let prompt: String
    var note: String?
    var digits = false
    var format: (String) -> String = { $0 }
    let parse: (String) -> UnitSetting?
    @Environment(Fleet.self) private var fleet
    /// What has been typed; nil while the field shows the unit's own value.
    @State private var draft: String?

    var body: some View {
        let setting = draft.flatMap(parse)
        let changed = draft != nil && draft != current
        LabeledContent {
            HStack {
                EntryField(text: Binding(get: { draft ?? current ?? "" }, set: { draft = $0 }), label: key.label, prompt: prompt, width: 120,
                           digits: digits, valid: !changed || setting != nil, format: format, submit: { send(setting) }, cancel: { draft = nil })
                if changed {
                    Button("Set") { send(setting) }.disabled(setting == nil)
                    Button("Cancel") { draft = nil }
                }
            }
            .disabled(!editable(fleet, key, mac))
        } label: {
            SettingLabel(key: key, mac: mac, note: note)
        }
    }

    private func send(_ setting: UnitSetting?) {
        guard let setting else { return }
        fleet.change(setting, on: mac)
        draft = nil
    }
}

/// User bits, shown as 11 05 26 00: with colons they pass for a timecode (owner, 29 Dec 2026).
struct UserBitsField: View {
    let mac: String
    let current: String?

    var body: some View {
        SettingText(mac: mac, key: .userBits, current: current.map { GroupedText.pairs($0, separator: " ") }, prompt: "00 00 00 00",
                    note: "A label saved with the timecode, not the time. Sync All gives every unit the source's",
                    digits: true, format: { GroupedText.pairs($0, separator: " ").uppercased() }, parse: SettingParse.userBits)
    }
}

enum SettingParse {
    /// Up to 7 printable ASCII characters (finding 51).
    static func name(_ s: String) -> UnitSetting? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.count <= 7, t.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 0x20 && $0.value < 0x7F }) else { return nil }
        return .name(t)
    }

    /// Eight hex digits, colons and spaces optional.
    static func userBits(_ s: String) -> UnitSetting? {
        let hex = s.filter { !":. ".contains($0) }
        guard hex.count == 8, let b = [UInt8](hex: hex) else { return nil }
        return .userBits(b)
    }
}

/// Every setting the app can change on a recorder, with the actions that go with them: recording,
/// audio, timecode, date and time, and the unit itself.
struct RecorderSettingsSections: View {
    let recorder: Recorder
    let now: Double
    /// Which of them: the page puts each part in a column of its own.
    enum Part { case recording, audio, timecode, unit }
    let part: Part
    @Environment(Fleet.self) private var fleet
    @State private var confirmOff = false

    var body: some View {
        let mac = recorder.id
        let m = recorder.modes, s = recorder.settings, t = recorder.track, u = recorder.unit
        switch part {
        case .recording:
            Section {
                SettingText(mac: mac, key: .name, current: u?.name, prompt: "7 characters", note: "Up to 7 characters, shown on the unit", parse: SettingParse.name)
                SettingPicker(mac: mac, key: .recordMode, options: SettingOptions.recordMode, current: m?.recordMode,
                              note: "Always didn't start a take when set (finding 55)") { .recordMode($0) }
                SettingPicker(mac: mac, key: .colour, options: SettingOptions.colour, current: m?.colour) { .colour($0) }
                SettingPicker(mac: mac, key: .inputMode, options: SettingOptions.inputMode, current: m?.inputMode) { .inputMode($0) }
                SettingPicker(mac: mac, key: .outputMode, options: SettingOptions.outputMode, current: m?.outputMode,
                              note: "Sidus won't record with LTC 3 V out; untried here") { .outputMode($0) }
            } header: {
                Text("Recording Settings")
            } footer: {
                Text("Each change is sent, then read back from the unit; the value shown is always the unit's own. Only gain and headphone volume can change during a take.")
            }
        case .audio:
            Section("Audio Settings") {
                SettingPicker(mac: mac, key: .gain, options: SettingOptions.gain.map { SettingOption(value: $0, text: "\($0) dB") },
                              current: recorder.gain, note: "Left and right together") { .gain($0) }
                LabeledContent {
                    Stepper(value: Binding(get: { s?.monitor ?? 0 }, set: { fleet.change(.monitorVolume($0), on: mac) }),
                            in: SettingOptions.monitorVolume) {
                        Text(s.map { "\($0.monitor)" } ?? "–").monospacedDigit()
                    }
                    .disabled(!(fleet.cannotChange(.monitorVolume, on: mac) == nil && recorder.pendingSettings[.monitorVolume] == nil))
                } label: {
                    SettingLabel(key: .monitorVolume, mac: mac, note: "The unit's own headphone socket")
                }
                SettingPicker(mac: mac, key: .channels, options: SettingOptions.channels, current: s?.channels) { .channels($0) }
                SettingPicker(mac: mac, key: .bitDepth, options: SettingOptions.bitDepth, current: s?.bitDepth) { .bitDepth($0) }
                LabeledContent("Sample rate", value: s?.sampleRateText ?? "–")
                if let t {
                    SettingPicker(mac: mac, key: .lowCut, options: SettingOptions.lowCut, current: t.lowCutHz,
                                  note: t.lowCutOn ? nil : "The unit reports low cut off") { .lowCut($0, current: t) }
                    SettingToggle(mac: mac, key: .limiter, isOn: t.limiterOn,
                                  note: "Threshold \(t.limiterThreshold) dB: fixed on this firmware (finding 105)") { .limiter($0, current: t) }
                } else {
                    LabeledContent("Low cut", value: "–")
                    LabeledContent("Limiter", value: "–")
                }
            }
        case .timecode:
            Section("Timecode") {
                LabeledContent("Timecode") {
                    RollingTimecode(roll: recorder.timecodeRoll, rate: recorder.frameRate) { Text($0?.text ?? "–").monospacedDigit() }
                }
                SyncRow(mac: mac)
                SettingPicker(mac: mac, key: .timecodeMode, options: SettingOptions.timecodeMode, current: u?.timecodeMode,
                              note: "Free run jumped the timecode to time of day (finding 66): sync afterwards") { .timecodeMode($0) }
                LabeledContent("Frame rate", value: recorder.timecodeStatus?.frameRateText ?? u?.frameRateText ?? "–")
                TimecodeEntry(mac: mac)
                SyncButtons(mac: mac)
                UserBitsField(mac: mac, current: recorder.timecodeStatus?.userBitsText)
            }
            Section("Date and Time") {
                LabeledContent {
                    Text(recorder.clock?.text ?? "–")
                        .foregroundStyle(recorder.clockOffset.map { abs($0) > 120 } ?? false ? Theme.error : .primary)
                } label: {
                    Text("Date and time")
                    if let o = recorder.clockOffset { Text(abs(o) > 120 ? "\(Int(o / 60)) min from the Mac's" : String(format: "%+.0f s from the Mac's", o)) }
                }
                LabeledContent {
                    Button("Set to Mac's Time") { fleet.setClock(recorder) }
                        .disabled(recorder.status?.state == .recording || recorder.record.node == nil)
                } label: {
                    Text("Set date and time")
                    Text("Not during a take")
                }
            }
        case .unit:
            Section {
                SettingPicker(mac: mac, key: .batteryType, options: SettingOptions.batteryType, current: u?.batteryType,
                              note: "Sets how the unit judges its battery") { .batteryType($0) }
                SettingPicker(mac: mac, key: .standby, options: SettingOptions.standby, current: recorder.general?.standby) { .standby($0) }
                SettingPicker(mac: mac, key: .language, options: SettingOptions.language, current: recorder.general?.language) { .language($0) }
                SettingToggle(mac: mac, key: .findMe, isOn: recorder.timecodeStatus?.findMe,
                              note: "Whether the unit shows it hasn't been checked") { .findMe($0) }
                LabeledContent {
                    Button("Turn Off…", role: .destructive) { confirmOff = true }
                        .disabled(recorder.status?.state == .recording || recorder.pending != nil || !recorder.link.canBeAsked)
                } label: {
                    Text("Power")
                    Text("It has to be switched on again on the unit")
                }
            } header: {
                Text("Unit Settings")
            } footer: {
                Text("Formatting the card did nothing on firmware 2.0 (finding 101) and hasn't been tried on 2.2, so it isn't offered. Frame rate can't be changed: only one rate has been seen on our units and what its index means isn't settled.")
            }
            .confirmationDialog("Turn off \(recorder.name)?", isPresented: $confirmOff) {
                Button("Turn Off", role: .destructive) { fleet.turnOff(mac) }
            }
        }
    }
}

/// What the app can change on a timecode box (finding 75: its other modes weren't applied).
struct TimecodeSettingsSection: View {
    let box: TimecodeBox
    @Environment(Fleet.self) private var fleet

    var body: some View {
        Section {
            SettingText(mac: box.id, key: .name, current: box.unit?.name, prompt: "7 characters", note: "Up to 7 characters, shown on the unit", parse: SettingParse.name)
            SettingToggle(mac: box.id, key: .findMe, isOn: box.status?.findMe,
                          note: "Whether the unit shows it hasn't been checked") { .findMe($0) }
        } header: {
            Text("Settings")
        } footer: {
            Text("Each change is sent, then read back from the unit; the value shown is always the unit's own. The TC-1 acknowledged output and sync mode changes but didn't apply them, so they aren't offered.")
        }
    }
}
