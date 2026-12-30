import SwiftUI

/// Screen one: every device as a card, in three sections, under one toolbar. The toolbar holds
/// every fleet-wide action, one menu per kind of device; a card's context menu holds that device's
/// own. A card opens its page.
struct ContentView: View {
    @Environment(Fleet.self) private var fleet
    @State private var path: [Route] = []
    @State private var removing: DeviceRecord?

    var body: some View {
        @Bindable var fleet = fleet
        let _ = openFromArguments()
        NavigationStack(path: $path) {
            root
                .navigationTitle("Unpleasant Production")
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .recorder(let id): if let r = fleet.recorder(id) { RecorderDetail(recorder: r).id(id) }
                    case .timecode(let id): if let b = fleet.timecodeBox(id) { TimecodeDetail(box: b) }
                    case .light(let id): if let l = fleet.light(id) { LightDetail(light: l) }
                    case .scene(let id): SceneDetail(id: id)
                    }
                }
        }
        .onChange(of: fleet.urgent.isEmpty) { _, empty in
            // Bounce the Dock icon until the app is looked at, if it isn't in front.
            if !empty { NSApp.requestUserAttention(.criticalRequest) }
        }
        .overlay(alignment: .bottom) { TimecodeProgress() }
        .modifier(UrgentAlert(path: $path))
        .onChange(of: fleet.editingScene) { _, id in
            guard let id else { return }
            path = [.scene(id)]
            fleet.editingScene = nil
        }
        .sheet(item: $fleet.adding) { AddDeviceSheet(kind: $0) }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: .constant(removing != nil), presenting: removing) { d in
            Button("Remove \(d.name)", role: .destructive) { fleet.remove(d.mac); removing = nil }
            Button("Cancel", role: .cancel) { removing = nil }
        }
        .modifier(FleetActionDialog())
    }

    /// The cards, unless Bluetooth or the saved device list is unusable, which takes the window.
    @ViewBuilder private var root: some View {
        if let problem = fleet.bluetoothProblem {
            BluetoothUnavailable(problem: problem)
        } else if let error = fleet.libraryError {
            ContentUnavailableView {
                Label("Can't Read the Device List", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Library.url]) }
            }
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                ScrollView { DeviceGrid(removing: $removing) }
                    .navigationSubtitle([fleet.replayText, fleet.recordingSummary()].compactMap { $0 }.joined(separator: " · "))
            }
            .toolbar { GridToolbar() }
        }
    }

    /// `--open <name>` starts on that device's page (for checking screens against replays). Acts
    /// once, when the device is known: going back must not reopen it.
    @MainActor private static var openedFromArguments = false

    private func openFromArguments() {
        let args = CommandLine.arguments
        guard !Self.openedFromArguments, let i = args.firstIndex(of: "--open"), i + 1 < args.count else { return }
        let name = args[i + 1]
        let route: Route? = fleet.recorders.first(where: { $0.name == name }).map { .recorder($0.id) }
            ?? fleet.timecodes.first(where: { $0.name == name }).map { .timecode($0.id) }
            ?? fleet.lights.first(where: { $0.name == name }).map { .light($0.id) }
            ?? fleet.scenes.first(where: { $0.name == name }).map { .scene($0.id) }
        if let route {
            Self.openedFromArguments = true
            DispatchQueue.main.async { path = [route] }
        }
    }
}

/// The main toolbar: a menu of fleet-wide actions per kind of device, Refresh, Add, and the one
/// prominent button, Record All (Stop All while anything is recording).
private struct GridToolbar: ToolbarContent {
    @Environment(Fleet.self) private var fleet

    var body: some ToolbarContent {
        if !fleet.recorders.isEmpty {
            ToolbarItem {
                Menu("Microphones", systemImage: DeviceKind.recorder.symbol) { MicrophoneActions() }
                    .labelStyle(.titleAndIcon)
                    .help("Actions for every microphone")
            }
        }
        if !fleet.lights.isEmpty {
            ToolbarItem {
                Menu("Lighting", systemImage: DeviceKind.light.symbol) { LightingActions() }
                    .labelStyle(.titleAndIcon)
                    .help("Scenes and every light")
            }
        }
        ToolbarSpacer(.fixed)
        if !fleet.recorders.isEmpty {
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { fleet.refreshAll() }
                    .disabled(fleet.refreshable.isEmpty)
                    .help("Read settings, battery and card again from every linked microphone. Audio pauses for about two seconds.")
            }
        }
        ToolbarItem {
            Menu("Add", systemImage: "plus") { AddActions() }
                .help("Add a microphone, timecode box, light or scene")
        }
        if !fleet.recorders.isEmpty {
            ToolbarSpacer(.fixed)
            ToolbarItem {
                if fleet.stoppable.isEmpty {
                    Button("Record All…", systemImage: "record.circle") { fleet.confirming = .recordAll }
                        .labelStyle(.titleAndIcon)
                        .buttonStyle(.glassProminent)
                        .tint(Theme.recording)
                        .disabled(fleet.startable.isEmpty)
                        .help("Start every microphone")
                } else {
                    Button("Stop All…", systemImage: "stop.fill") { fleet.confirming = .stopAll }
                        .labelStyle(.titleAndIcon)
                        .buttonStyle(.glassProminent)
                        .help("Stop every microphone that is recording")
                }
            }
        }
    }
}

// The fleet-wide actions, by kind of device. Each list is used by its toolbar menu and by the menu
// bar (which adds the keyboard shortcuts), so the two can't drift apart. Anything that changes the
// units asks first.

struct MicrophoneActions: View {
    var shortcuts = false
    @Environment(Fleet.self) private var fleet

    var body: some View {
        Button("Record All…", systemImage: "record.circle") { fleet.confirming = .recordAll }
            .keyboardShortcut(shortcuts ? KeyboardShortcut("r", modifiers: [.command, .shift]) : nil)
            .disabled(fleet.startable.isEmpty)
        Button("Stop All…", systemImage: "stop.fill") { fleet.confirming = .stopAll }
            .keyboardShortcut(shortcuts ? KeyboardShortcut(".", modifiers: [.command, .shift]) : nil)
            .disabled(fleet.stoppable.isEmpty)
        Divider()
        Button("Set All Clocks…", systemImage: "calendar.badge.clock") { fleet.confirming = .setClocks }
            .disabled(fleet.clockTargets.isEmpty)
        Button("Refresh All Settings", systemImage: "arrow.clockwise") { fleet.refreshAll() }
            .keyboardShortcut(shortcuts ? KeyboardShortcut("r") : nil)
            .disabled(fleet.refreshable.isEmpty)
    }
}

struct LightingActions: View {
    var shortcuts = false
    @Environment(Fleet.self) private var fleet

    var body: some View {
        ForEach(Array(fleet.scenes.enumerated()), id: \.element.id) { i, scene in
            Button {
                fleet.apply(scene)
            } label: {
                if fleet.activeScene?.id == scene.id { Label(scene.name, systemImage: "checkmark") } else { Text(scene.name) }
            }
            .keyboardShortcut(shortcuts && i < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(i + 1)"))) : nil)
        }
        if fleet.scenes.isEmpty { Text("No Scenes") }
        Divider()
        Button("All Lights On", systemImage: "lightbulb.max") { fleet.allLightsOn() }
            .disabled(!fleet.controllableLights.contains { $0.state != nil })
        Button("All Lights Off", systemImage: "lightbulb.slash") { fleet.allLightsOff() }
            .disabled(fleet.controllableLights.isEmpty)
    }
}

struct AddActions: View {
    var shortcuts = false
    @Environment(Fleet.self) private var fleet

    var body: some View {
        // ⌘N, ⇧⌘N, ⌥⌘N.
        let modifiers: [DeviceKind: EventModifiers] = [.recorder: .command, .timecode: [.command, .shift], .light: [.command, .option]]
        ForEach(DeviceKind.allCases, id: \.self) { k in
            Button(k.addTitle, systemImage: k.symbol) { fleet.adding = k }
                .keyboardShortcut(shortcuts ? KeyboardShortcut("n", modifiers: modifiers[k] ?? .command) : nil)
        }
        Divider()
        Button("Add Scene", systemImage: "lightbulb.2") { fleet.editingScene = fleet.newSceneFromLights().id }
            .disabled(fleet.lights.allSatisfy { $0.state == nil })
    }
}

/// The confirmation for every fleet-wide action, wherever it was asked for: section headers,
/// toolbars, the Devices menu, a card's context menu.
struct FleetActionDialog: ViewModifier {
    @Environment(Fleet.self) private var fleet

    func body(content: Content) -> some View {
        content.confirmationDialog(title, isPresented: .constant(fleet.confirming != nil), presenting: fleet.confirming) { action in
            let checks = fleet.timecodeChecks()
            switch action {
            case .recordAll:
                Button("Record All") { fleet.setRecordingAll(true); fleet.confirming = nil }
            case .stopAll:
                Button("Stop All", role: .destructive) { fleet.setRecordingAll(false); fleet.confirming = nil }
            case .stop(let mac):
                if let r = fleet.recorder(mac) {
                    Button("Stop Recording", role: .destructive) { fleet.setRecording(r, false); fleet.confirming = nil }
                }
            case .syncTo(let mac):
                if checks.rolling.isEmpty, fleet.canSync(through: mac) {
                    Button(checks.unknown.isEmpty ? "Sync All" : "Sync Anyway", role: checks.unknown.isEmpty ? nil : .destructive) {
                        fleet.syncAll(to: mac); fleet.confirming = nil
                    }
                }
            case .setTimeOfDay(let mac):
                if fleet.canSetTimecode(mac) {
                    Button("Set Timecode") { fleet.setTimecode(mac, to: .timeOfDay); fleet.confirming = nil }
                }
            case .setClocks:
                if checks.rolling.isEmpty {
                    Button("Set Clocks") { fleet.setAllClocks(); fleet.confirming = nil }
                }
            }
            Button("Cancel", role: .cancel) { fleet.confirming = nil }
        } message: { action in
            if let text = message(action) { Text(text) }
        }
    }

    private var title: String {
        switch fleet.confirming {
        case .recordAll: count("Start recording on", fleet.startable.count)
        case .stopAll: count("Stop recording on", fleet.stoppable.count)
        case .stop(let mac): "Stop recording on \(fleet.name(of: mac))?"
        case .syncTo(let mac): "Sync every unit's timecode to \(fleet.name(of: mac))?"
        case .setTimeOfDay(let mac): "Set \(fleet.name(of: mac))'s timecode to the time of day?"
        case .setClocks: count("Set the date and time on", fleet.clockTargets.count)
        case nil: ""
        }
    }

    private func count(_ verb: String, _ n: Int) -> String { "\(verb) \(n) microphone\(n == 1 ? "" : "s")?" }

    /// Only what the operator can't see for themselves: why it can't be done, or that a take is at
    /// risk. The title says the rest (owner, 29 Dec 2026).
    private func message(_ action: FleetAction) -> String? {
        let checks = fleet.timecodeChecks()
        let now = fleet.now()
        switch action {
        case .recordAll, .stopAll:
            let targets = action == .recordAll ? fleet.startable : fleet.stoppable
            let silent = targets.filter { r in r.statusAt.map { now - $0 > Health.lostAfter(recording: r.status?.state == .recording) } ?? true }
            return silent.isEmpty ? nil : "No recent status from \(silent.map(\.name).joined(separator: ", ")); the command may not reach them."
        case .stop:
            return nil
        case .setTimeOfDay(let mac):
            return fleet.canSetTimecode(mac) ? nil : "Not now: \(fleet.name(of: mac)) is recording, isn't answering, or a sync is running."
        case .syncTo(let mac):
            if !checks.rolling.isEmpty {
                return "Not while recording: a sync splits a rolling recorder's file and loses audio. Stop \(checks.rolling.joined(separator: ", ")) first."
            }
            guard fleet.canSync(through: mac) else { return "\(fleet.name(of: mac)) isn't answering, or another sync is still being checked." }
            return checks.unknown.isEmpty ? nil
                : "No fresh status from \(checks.unknown.joined(separator: ", ")): if any of them is recording, its file will split."
        case .setClocks:
            return checks.rolling.isEmpty ? nil : "Not while recording. Stop \(checks.rolling.joined(separator: ", ")) first."
        }
    }
}

/// The grid of cards: each kind of device under a plain heading, the scenes above the lights.
struct DeviceGrid: View {
    @Binding var removing: DeviceRecord?
    @Environment(Fleet.self) private var fleet
    /// The mic card a dragged card would land in front of.
    @State private var dropTarget: String?

    private let columns = [GridItem(.adaptive(minimum: 290, maximum: 380), spacing: 14, alignment: .top)]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(DeviceKind.allCases, id: \.self) { k in
                if count(k) > 0 {
                    Text(k.sectionTitle)
                        .font(.title3.weight(.semibold))
                        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
                    if k == .light { SceneBar().padding(.bottom, 6) }
                    cards(k)
                }
            }
            if fleet.recorders.isEmpty && fleet.timecodes.isEmpty && fleet.lights.isEmpty {
                ContentUnavailableView {
                    Label("No Devices", systemImage: "square.grid.2x2")
                } description: {
                    Text("Add a microphone, timecode box or light with the + button.")
                }
                .padding(.top, 80)
            }
        }
        .padding(.bottom, 60)
    }

    private func count(_ k: DeviceKind) -> Int {
        switch k {
        case .recorder: fleet.recorders.count
        case .timecode: fleet.timecodes.count
        case .light: fleet.lights.count
        }
    }

    @ViewBuilder private func cards(_ k: DeviceKind) -> some View {
        switch k {
        case .recorder: grid(dropAtEnd: true) { ForEach(fleet.recorders) { r in micCard(r) } }
        case .timecode: grid { ForEach(fleet.timecodes) { b in card(.timecode(b.id), b.record) { TimecodeCard(box: b) } } }
        case .light: grid { ForEach(fleet.lights) { l in card(.light(l.id), l.record) { LightCard(light: l) } } }
        }
    }

    private func grid<Cards: View>(dropAtEnd: Bool = false, @ViewBuilder cards: () -> Cards) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 14) { cards() }
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
            .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 16)
            .contentShape(.rect)
            .dropDestination(for: String.self) { macs, _ in
                // A card dropped outside any card goes last.
                guard dropAtEnd, let mac = macs.first, fleet.recorder(mac) != nil else { return false }
                withAnimation(.snappy) { fleet.move(mac, before: nil) }
                return true
            }
    }
    private func micCard(_ r: Recorder) -> some View {
        card(.recorder(r.id), r.record) { RecorderCard(recorder: r) }
            .draggable(r.id) { RecorderCard(recorder: r).frame(width: 300).environment(fleet) }
            .dropDestination(for: String.self) { macs, _ in
                guard let mac = macs.first, fleet.recorder(mac) != nil else { return false }
                withAnimation(.snappy) { fleet.move(mac, before: r.id) }
                return true
            } isTargeted: { dropTarget = $0 ? r.id : (dropTarget == r.id ? nil : dropTarget) }
            .overlay(alignment: .leading) {
                if dropTarget == r.id { Capsule().fill(Color.accentColor).frame(width: 4).offset(x: -9) }
            }
    }

    private func card<C: View>(_ route: Route, _ record: DeviceRecord, @ViewBuilder content: () -> C) -> some View {
        NavigationLink(value: route) { content() }
            .buttonStyle(.plain)
            .contextMenu {
                CardMenu(record: record)
                Divider()
                Button("Remove \(record.name)…", systemImage: "trash", role: .destructive) { removing = record }
            }
    }
}

/// Chooses the unit the others' timecode is compared with. Sends nothing to any unit.
private struct ReferenceButton: View {
    let mac: String
    @Environment(Fleet.self) private var fleet

    var body: some View {
        if fleet.library.timecodeReference == mac {
            Button("Stop Using as Timecode Reference", systemImage: "clock.badge.xmark") { fleet.setTimecodeReference(nil) }
        } else {
            Button("Set as Timecode Reference", systemImage: "clock.badge.checkmark") { fleet.setTimecodeReference(mac) }
        }
    }
}

/// A card's context menu: that device's own actions. Fleet-wide ones are in the toolbar.
private struct CardMenu: View {
    let record: DeviceRecord
    @Environment(Fleet.self) private var fleet

    var body: some View {
        switch record.kind {
        case .recorder:
            if let r = fleet.recorder(record.mac) {
                if !r.clearable.isEmpty {
                    Button(r.clearable.count == 1 ? "Acknowledge “\(Health.key(r.clearable[0]))”" : "Acknowledge \(r.clearable.count) Warnings",
                           systemImage: "checkmark.circle") { r.acknowledge(now: fleet.now()) }
                    Divider()
                }
                if r.status?.state == .recording {
                    Button("Stop Recording…", systemImage: "stop.fill") { fleet.confirming = .stop(r.id) }
                        .disabled(r.record.node == nil || r.pending != nil)
                } else {
                    Button("Record", systemImage: "record.circle") { fleet.setRecording(r, true) }
                        .disabled(r.record.node == nil || r.pending != nil)
                }
                Toggle(isOn: Binding(get: { fleet.listening == r.id }, set: { fleet.listen(to: $0 ? r.id : nil) })) {
                    Label("Listen", systemImage: "headphones")
                }
                Divider()
                Button("Sync All to \(r.name)…", systemImage: "clock.arrow.2.circlepath") { fleet.confirming = .syncTo(r.id) }
                    .disabled(!fleet.canSync(through: r.id))
                Button("Set Timecode to Time of Day…", systemImage: "clock") { fleet.confirming = .setTimeOfDay(r.id) }
                    .disabled(!fleet.canSetTimecode(r.id))
                ReferenceButton(mac: r.id)
                Button("Set Clock to Mac's Time", systemImage: "calendar.badge.clock") { fleet.setClock(r) }
                    .disabled(r.status?.state == .recording || r.record.node == nil)
                Button("Refresh Settings", systemImage: "arrow.clockwise") { fleet.refresh(r) }
                    .disabled(!r.link.isLinked)
            }
        case .timecode:
            Button("Sync All to \(record.name)…", systemImage: "clock.arrow.2.circlepath") { fleet.confirming = .syncTo(record.mac) }
                .disabled(!fleet.canSync(through: record.mac))
            Button("Set Timecode to Time of Day…", systemImage: "clock") { fleet.confirming = .setTimeOfDay(record.mac) }
                .disabled(!fleet.canSetTimecode(record.mac))
            ReferenceButton(mac: record.mac)
        case .light:
            if let l = fleet.light(record.mac), l.controllable, let model = l.model {
                let on = l.state?.on ?? false
                Button(on ? "Turn Off" : "Turn On", systemImage: "power") {
                    var s = l.state ?? model.startingState
                    s.on = !on
                    fleet.set(l, to: s)
                }
                Button("Identify", systemImage: "light.beacon.max") { fleet.identify(l) }
                    .disabled(!fleet.canIdentify(l))
            }
        }
    }
}
