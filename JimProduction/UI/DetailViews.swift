import SwiftUI

/// Screen two for a recorder: the big waveform across the top, then the last hour's signal, every
/// status field, its audio checks and settings in columns, and its log. Its stream runs while the page is open (audio
/// checks of the others wait); sound only with Listen. Record, Listen and Refresh sit in the
/// toolbar; every other action is in the section it belongs to.
struct RecorderDetail: View {
    let recorder: Recorder
    @Environment(Fleet.self) private var fleet
    @State private var confirmStop = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let now = fleet.now()
            let health = recorder.health(now: now)
            DetailGrid(blocks: [
                AnyView(Group {
                    RejoinSection(mac: recorder.id, name: recorder.name)
                    Section {
                        SignalGraph(recorder: recorder, showScale: true).frame(height: 140)
                    } header: {
                        Text("Low Res Input Signal")
                    } footer: {
                        Text("The unit's own meter, one reading about every second, so short sounds and clips between readings are missed. It can't show anything quieter than -60 dBFS, so a quiet room is a flat line; the audio checks tell that from an unplugged mic.")
                    }
                    Section("Recording") { recordingRows }
                    CheckHistorySection(recorder: recorder)
                }),
                AnyView(Group {
                    Section("Audio") { audioRows }
                    RecorderSettingsSections(recorder: recorder, now: now, part: .audio)
                    RecorderSettingsSections(recorder: recorder, now: now, part: .recording)
                }),
                AnyView(RecorderSettingsSections(recorder: recorder, now: now, part: .timecode)),
                AnyView(Group {
                    Section("Unit") { unitRows }
                    RecorderSettingsSections(recorder: recorder, now: now, part: .unit)
                }),
            ], log: recorder.log) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        RecordBadge(health: health, elapsed: recorder.elapsedRoll)
                        if case .stalled(let why) = health.verdict { Text(why).foregroundStyle(Theme.error) }
                        if recorder.pending != nil {
                            ProgressView().controlSize(.small)
                            Text("Waiting for the unit to confirm").foregroundStyle(.secondary)
                        }
                        Spacer()
                        BatteryView(bars: recorder.batteryBars)
                        LinkLine(phase: recorder.link, age: health.age)
                    }
                    WaveformView(recorder: recorder, showScale: true).frame(height: 160)
                    Text("Live while this page is open. Automated audio checks of the other microphones wait until it closes.")
                        .font(.caption).foregroundStyle(.secondary)
                    if !health.warnings.isEmpty { WarningList(warnings: health.warnings, alerts: health.alertTexts) }
                    if !health.acknowledged.isEmpty {
                        Label("Acknowledged: \(health.acknowledged.joined(separator: ", "))", systemImage: "checkmark")
                            .font(Theme.labelFont).foregroundStyle(Theme.textDim)
                    }
                    if !health.clearable.isEmpty {
                        Button("Acknowledge", systemImage: "checkmark.circle") { recorder.acknowledge(now: fleet.now()) }
                            .help("Clear this unit's alarms; they stay in its log")
                    }
                }
                .panel()
            }
        }
        .navigationTitle(recorder.name)
        .toolbar { actions }
        .onAppear { fleet.openPage(recorder.id) }
        .onDisappear { fleet.closePage(recorder.id) }
        .confirmationDialog("Stop recording on \(recorder.name)?", isPresented: $confirmStop) {
            Button("Stop Recording", role: .destructive) { fleet.setRecording(recorder, false) }
        }
    }

    @ToolbarContentBuilder
    private var actions: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Refresh Settings", systemImage: "arrow.clockwise") { fleet.refresh(recorder) }
                .disabled(!recorder.link.isLinked)
                .help("Read settings, battery and card again. Audio pauses for about two seconds.")
            let listening = fleet.listening == recorder.id
            Toggle(isOn: Binding(get: { listening }, set: { fleet.listen(to: $0 ? recorder.id : nil) })) {
                Label("Listen", systemImage: "headphones")
            }
            .help("Play this unit's monitor audio")
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            if recorder.status?.state == .recording {
                Button("Stop Recording…", systemImage: "stop.fill") { confirmStop = true }
                    .disabled(recorder.record.node == nil)
            } else {
                Button("Record", systemImage: "record.circle") { fleet.setRecording(recorder, true) }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.recording)
                    .disabled(recorder.record.node == nil || recorder.pending != nil)
            }
        }
    }

    @ViewBuilder
    private var recordingRows: some View {
        let s = recorder.status
        if let s, recorder.health(now: fleet.now()).verdict == .recording {
            RollingElapsed(roll: recorder.elapsedRoll) { LabeledContent("Elapsed", value: clockText($0 ?? s.elapsed)).monospacedDigit() }
        } else {
            LabeledContent("Elapsed", value: s.map { clockText($0.elapsed) } ?? "–")
        }
        LabeledContent("Card time left", value: s.map { cardTimeText($0.remaining) } ?? "–")
        LabeledContent("Card", value: recorder.card.map { c in c.freeMB.map { "\($0 / 1024) GB free, \(c.files) files" } ?? "No card" } ?? "–")
    }

    @ViewBuilder
    private var audioRows: some View {
        let set = recorder.settings
        LabeledContent("Level / peak / floor", value: recorder.audioAt == nil ? "–" :
            String(format: "%.0f / %.0f / %.0f dBFS", recorder.rmsDB, recorder.peakDB, recorder.floorDB))
        LabeledContent("Format", value: set.map { "\($0.sampleRateText), \($0.bitDepthText), \($0.channelsText)" } ?? "–")
        LabeledContent {
            Text("\(recorder.packets) received, \(recorder.lostPackets) lost (\(String(format: "%.2f", recorder.lossPercent))% last minute)")
        } label: {
            Text("Monitor packets")
            Text("The Bluetooth stream only; the recording on the card is separate")
        }
    }

    @ViewBuilder
    private var unitRows: some View {
        LabeledContent("Battery", value: recorder.unit.map { "\(recorder.batteryBars ?? $0.batteryBars)/5, \($0.batteryTypeText)\($0.charging ? ", charging" : "")" } ?? "–")
        VersionRow(versions: recorder.versions)
        LabeledContent("Node", value: recorder.record.node.map(String.init) ?? "–")
        LabeledContent("MAC", value: recorder.record.mac)
    }
}

/// The unit's firmware, as it last reported it.
struct VersionRow: View {
    let versions: UnitVersions?

    var body: some View {
        LabeledContent {
            Text(versions?.firmware ?? "–")
        } label: {
            Text("Firmware")
            if let v = versions { Text("Hardware \(v.hardware), Bluetooth \(v.bluetooth)") }
        }
    }
}

/// A device's log, newest first. The full log is on disk.
struct LogPanel: View {
    let log: DeviceLog

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Log").font(.headline).padding(.leading, 10)
            ScrollView {
                LazyVStack(spacing: 7) {
                    ForEach(log.entries.suffix(200).reversed()) { e in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: symbol(e.level)).foregroundStyle(color(e.level)).frame(width: 16)
                            Text(e.date.formatted(date: .omitted, time: .standard)).foregroundStyle(.secondary).monospacedDigit()
                                .frame(width: 90, alignment: .leading)
                            Text(e.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(14)
            }
            .frame(height: 280)
            .background(.quinary, in: Theme.cardShape)
            Text("Every entry is also written to ~/Library/Application Support/jim-production/Logs.")
                .font(.caption).foregroundStyle(.secondary).padding(.leading, 10)
        }
    }

    private func symbol(_ l: LogEntry.Level) -> String {
        switch l {
        case .info: "info.circle"
        case .command: "arrow.up.circle"
        case .warning: "exclamationmark.triangle.fill"
        case .alarm: "exclamationmark.octagon.fill"
        }
    }

    private func color(_ l: LogEntry.Level) -> Color {
        switch l {
        case .info: .secondary
        case .command: Theme.accent
        case .warning: Theme.warning
        case .alarm: Theme.error
        }
    }
}

/// Shown when an added unit advertises as on no network (a join that didn't take, a Bluetooth
/// reset, or deleted in Sidus): joins it under its saved node id, after the operator confirms.
struct RejoinSection: View {
    let mac: String
    let name: String
    @Environment(Fleet.self) private var fleet

    var body: some View {
        if fleet.resetAdvert(mac) != nil, fleet.unit(mac)?.link.isJoining == false, let net = fleet.library.network,
           let node = fleet.library.devices.first(where: { $0.mac == mac })?.node {
            Section {
                LabeledContent {
                    Button("Join Again") { fleet.join(mac) }
                } label: {
                    Text("Not on any network")
                    Text("It's advertising as on no network, so it can't link. The app tried to join it to \(net.description) as node \(node); this tries again.")
                }
            }
        }
    }
}

struct TimecodeDetail: View {
    let box: TimecodeBox
    @Environment(Fleet.self) private var fleet

    var body: some View {
        // Ticks once a second so the Rejoin row appears and goes with the unit's adverts.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            DetailGrid(blocks: [
                AnyView(Group {
                    RejoinSection(mac: box.id, name: box.name)
                    Section("Timecode") {
                        SyncRow(mac: box.id)
                        TimecodeEntry(mac: box.id)
                        SyncButtons(mac: box.id)
                        LabeledContent("Frame rate", value: box.status?.frameRateText ?? "–")
                        UserBitsField(mac: box.id, current: box.status?.userBitsText)
                    }
                }),
                AnyView(TimecodeSettingsSection(box: box)),
                AnyView(Group {
                    if let s = box.status {
                        Section("Unit") {
                            LabeledContent("Mode", value: "\(s.mode)")
                            LabeledContent("Charging", value: s.charging ? "Yes" : "No")
                            VersionRow(versions: box.versions)
                            LabeledContent("Node", value: box.record.node.map(String.init) ?? "–")
                            LabeledContent("MAC", value: box.record.mac)
                        }
                    }
                }),
            ], log: box.log) {
                TimecodeCard(box: box)
            }
        }
        .navigationTitle(box.name)
    }
}

/// Sync All to this unit, for a unit's Timecode section. Asks first.
struct SyncButtons: View {
    let mac: String
    @Environment(Fleet.self) private var fleet

    var body: some View {
        LabeledContent {
            Button("Sync All to This Unit…") { fleet.confirming = .syncTo(mac) }
                .disabled(!fleet.canSync(through: mac))
        } label: {
            Text("Sync to this unit")
            Text("Every unit takes this one's timecode")
        }
    }
}

struct LightDetail: View {
    let light: Light
    @Environment(Fleet.self) private var fleet

    var body: some View {
        DetailGrid(blocks: [
            AnyView(Group {
                if light.controllable, let model = light.model {
                    let state = light.state ?? model.startingState
                    Section {
                        Toggle("Power", isOn: Binding(get: { light.state?.on ?? false }) { v in change { $0.on = v } })
                        if model.hasColour {
                            Picker("Mode", selection: Binding(get: { state.colour.kind }) { k in change { $0.colour = start(k, from: $0.colour, model) } }) {
                                ForEach(model.kinds) { Text($0.rawValue).tag($0) }
                            }
                            .pickerStyle(.segmented)
                        }
                        LevelSlider(label: "Brightness", value: state.brightness, range: 0...100, unit: "%") { v in change { $0.brightness = v } }
                        switch state.colour {
                        case .white(let k, let gm):
                            LevelSlider(label: "Temperature", value: k, range: model.kelvin, step: 100, unit: " K") { v in
                                change { $0.colour = .white(kelvin: v, gm: gm) }
                            }
                            if model.hasTint {
                                LevelSlider(label: "Tint", value: gm, range: -50...50, unit: "", signed: true) { v in
                                    change { $0.colour = .white(kelvin: k, gm: v) }
                                }
                            }
                        case .colour(let h, let sat):
                            LevelSlider(label: "Hue", value: h, range: 0...359, unit: "°") { v in change { $0.colour = .colour(hue: v, saturation: sat) } }
                            LevelSlider(label: "Saturation", value: sat, range: 0...100, unit: "%") { v in change { $0.colour = .colour(hue: h, saturation: v) } }
                        case .effect(let e):
                            Picker("Effect", selection: Binding(get: { e }) { v in change { $0.colour = .effect(v) } }) {
                                ForEach(LightEffect.allCases) { Text($0.name).tag($0) }
                            }
                        }
                    } header: {
                        Text("Output")
                    } footer: {
                        Text(footer(model, state))
                    }
                }
            }),
            AnyView(Group {
                Section("Unit") {
                    LabeledContent("Model", value: light.model?.text ?? "Unknown")
                    LabeledContent("Link", value: light.link.text)
                    if !light.simulated {
                        LabeledContent("Signal", value: light.rssi.map { "\($0) dBm" } ?? "–")
                    }
                    LabeledContent("Identifier", value: light.id)
                    Button("Identify", systemImage: "light.beacon.max") { fleet.identify(light) }
                        .disabled(!fleet.canIdentify(light))
                        .help("Flash this light \(Fleet.identifyFlashes) times so you can find it, then put it back")
                }
                if light.simulated {
                    Section {
                        LabeledContent("Panel shows") {
                            HStack(spacing: 8) {
                                LightSwatch(state: light.mockShows)
                                Text(light.mockShows?.text ?? "–").monospacedDigit()
                            }
                        }
                        Button("Drop Link") { fleet.mockLights?.dropLink(light.id) }
                            .disabled(!light.link.isLinked)
                        Button("Cut Power") { fleet.mockLights?.dropLink(light.id, powerCut: true) }
                            .disabled(!light.link.isLinked)
                    } header: {
                        Text("Mock Panel")
                    } footer: {
                        Text("Not a real light. What the app sends goes through the same pacing and frames as a real one, and this stand-in reads the frames back and shows the result. Drop Link loses the light's link. Cut Power also puts the panel back to its own setting, as a real one that lost power would be. Either way it reconnects after \(Int(MockLights.reconnectAfter)) s and the app sets it again.")
                    }
                }
            }),
        ], log: light.log) {
            LightCard(light: light)
        }
        .navigationTitle(light.name)
    }

    /// Changes one thing about the light's output and sends it.
    private func change(_ edit: (inout LightState) -> Void) {
        guard let model = light.model else { return }
        var s = light.state ?? model.startingState
        edit(&s)
        fleet.set(light, to: s)
    }

    /// What a light starts on when switched to another mode.
    private func start(_ kind: LightColour.Kind, from c: LightColour, _ model: LightModel) -> LightColour {
        guard kind != c.kind else { return c }
        switch kind {
        case .white: return .white(kelvin: model.kelvin.upperBound, gm: 0)
        case .colour: return .colour(hue: 0, saturation: 100)
        case .effect: return .effect(.candle)
        }
    }

    private func footer(_ model: LightModel, _ s: LightState) -> String {
        var text = "Sent at most \(Int(1 / LightSender.interval)) times a second, newest value first: flooded panels lock up. Untested on our lights."
        if case .effect = s.colour { text += " Effect names come from an open-source list and haven't been checked on our panels." }
        if model.hasTint { text += " Tint runs from green (−50) to magenta (+50)." }
        return text
    }
}

/// A labelled slider for a whole-number setting, with its value on the right.
struct LevelSlider: View {
    let label: String
    let value: Int
    let range: ClosedRange<Int>
    var step = 1
    let unit: String
    var signed = false
    let set: (Int) -> Void

    var body: some View {
        LabeledContent(label) {
            Slider(value: Binding(get: { Double(value) }) { set(Int($0.rounded())) },
                   in: Double(range.lowerBound)...Double(range.upperBound), step: Double(step))
            Text("\(signed && value > 0 ? "+" : "")\(value)\(unit)").monospacedDigit().frame(width: 60, alignment: .trailing)
        }
    }
}
