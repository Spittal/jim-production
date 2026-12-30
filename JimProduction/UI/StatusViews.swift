import SwiftUI

/// One alert for everything the operator must see now (`Fleet.urgent`): a recorder stopped or
/// started without us, says REC but isn't writing, went silent while recording, ignored a command,
/// or had a setting changed on the unit. Events arriving while it is up join it. The cards keep
/// showing each problem after the alert is dismissed.
struct UrgentAlert: ViewModifier {
    @Binding var path: [Route]
    @Environment(Fleet.self) private var fleet
    /// The events the alert on screen lists. SwiftUI doesn't update an alert's text while it is
    /// up, so news closes it and opens it again with the full list.
    @State private var shown: [UrgentEvent] = []
    @State private var presented = false

    func body(content: Content) -> some View {
        content
            .alert(title(shown), isPresented: $presented) {
                let macs = Set(shown.map(\.mac))
                if macs.count == 1, let mac = macs.first, let name = shown.first?.name {
                    Button("Show \(name)") { show(mac) }
                }
                Button("OK", role: .cancel) { fleet.urgent = [] }
            } message: {
                Text(message(shown))
            }
            .onChange(of: fleet.urgent) { _, events in
                guard !events.isEmpty else { presented = false; return }
                guard presented else { shown = events; presented = true; return }
                presented = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    guard !fleet.urgent.isEmpty else { return }
                    shown = fleet.urgent
                    presented = true
                }
            }
    }

    private func title(_ events: [UrgentEvent]) -> String {
        let names = Set(events.map(\.name))
        return names.count == 1 ? "\(names.first!) Needs Attention" : "\(names.count) Microphones Need Attention"
    }

    private func message(_ events: [UrgentEvent]) -> String {
        let time = Date.FormatStyle(date: .omitted, time: .standard)
        let multiple = Set(events.map(\.name)).count > 1
        return events.map { "\($0.date.formatted(time))  \(multiple ? "\($0.name): " : "")\($0.text)" }
            .joined(separator: "\n")
    }

    private func show(_ mac: String) {
        fleet.urgent = []
        path = [.recorder(mac)]
    }
}

/// At the foot of the window on every screen: what a sync or timecode change is doing, then how it
/// ended. A good result goes by itself; a bad one stays until closed.
struct TimecodeProgress: View {
    @Environment(Fleet.self) private var fleet

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let progress = fleet.timecodeProgress()
            Group {
                if let progress {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(progress).monospacedDigit()
                    }
                    .bar()
                } else if let o = fleet.outcome {
                    HStack(spacing: 10) {
                        Image(systemName: o.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(o.ok ? Theme.good : Theme.warning)
                        Text(o.text)
                        Button("Close", systemImage: "xmark") { fleet.outcome = nil }
                            .labelStyle(.iconOnly).buttonStyle(.plain)
                    }
                    .bar()
                }
            }
            .animation(.snappy, value: progress == nil)
        }
    }
}

private extension View {
    func bar() -> some View {
        padding(.horizontal, 18).padding(.vertical, 11)
            .glassEffect(.regular, in: .capsule)
            .padding(20)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// In place of the cards while Bluetooth can't be used: nothing shown would be current.
struct BluetoothUnavailable: View {
    let problem: BluetoothProblem

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "antenna.radiowaves.left.and.right.slash")
        } description: {
            Text(text)
        } actions: {
            if let settings {
                Button(settings.title) { NSWorkspace.shared.open(settings.url) }
            }
        }
    }

    private var title: String {
        switch problem {
        case .off: "Bluetooth Is Off"
        case .unauthorized: "Bluetooth Not Allowed"
        case .unsupported: "No Bluetooth LE"
        }
    }

    private var text: String {
        let units = "A recorder that is rolling keeps recording to its card, but nothing here can be checked until Bluetooth is back."
        switch problem {
        case .off: return "Turn Bluetooth on to reach the recorders, timecode boxes and lights. " + units
        case .unauthorized: return "Allow Jim Production in System Settings › Privacy & Security › Bluetooth. " + units
        case .unsupported: return "This Mac has no Bluetooth Low Energy, which every device here needs."
        }
    }

    private var settings: (title: String, url: URL)? {
        switch problem {
        case .off: ("Open Bluetooth Settings", URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!)
        case .unauthorized: ("Open Privacy Settings", URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!)
        case .unsupported: nil
        }
    }
}

/// A lighting scene's settings: name, fade time and what it sets each light to. Selecting a scene
/// only shows it; Go to Scene applies it. Opened from a scene's Edit and from Add Scene.
struct SceneDetail: View {
    let id: UUID
    @Environment(Fleet.self) private var fleet
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false

    var body: some View {
        @Bindable var fleet = fleet
        if let i = fleet.scenes.firstIndex(where: { $0.id == id }) {
            let scene = fleet.scenes[i]
            Form {
                Section {
                    LabeledContent("Name") { EntryField(text: $fleet.scenes[i].name, label: "Name", width: 200) }
                    LabeledContent("Fade time") {
                        Slider(value: $fleet.scenes[i].fade, in: 0...Fleet.maxFade, step: 0.5)
                        Text(fadeText(scene.fade)).monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                } footer: {
                    Text("How long the lights take to reach this scene from wherever they are. At zero they cut straight to it.")
                }
                Section {
                    ForEach(fleet.lights) { l in
                        LabeledContent(l.name) {
                            HStack(spacing: 8) {
                                if let state = scene.lights[l.id] {
                                    LightSwatch(state: state)
                                    Text(state.text).monospacedDigit()
                                } else {
                                    Text("Not in this scene; left as it is").foregroundStyle(.secondary)
                                }
                                Menu {
                                    Button(scene.lights[l.id] == nil ? "Add with Its Current Setting" : "Take Its Current Setting",
                                           systemImage: "arrow.down.circle") { fleet.takeLight(l, into: id) }
                                        .disabled(l.state == nil || l.state == scene.lights[l.id])
                                    Button("Leave Out of Scene", systemImage: "minus.circle") { fleet.leaveOut(l, of: id) }
                                        .disabled(scene.lights[l.id] == nil)
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .help("Change \(l.name)'s part in this scene")
                            }
                        }
                    }
                } header: {
                    Text("Lights")
                } footer: {
                    Text("Set a light on its own page, then take its setting here with the … button, or use Update from Lights for all of them. A light left out of the scene is left as it is.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(scene.name)
            .navigationSubtitle(fleet.fade?.scene.id == id ? "Fading to this scene" : fleet.activeScene?.id == id ? "The lights are on this scene" : "")
            .toolbar {
                ToolbarItem {
                    Button("Delete Scene…", systemImage: "trash") { deleting = true }
                }
                ToolbarItem {
                    Button("Update from Lights", systemImage: "arrow.down.circle") { fleet.updateFromLights(id) }
                        .help("Replace this scene's settings with the lights' current ones")
                }
                ToolbarSpacer(.fixed)
                ToolbarItem {
                    Button("Go to Scene", systemImage: "play.fill") { fleet.apply(scene) }
                        .labelStyle(.titleAndIcon)
                        .buttonStyle(.glassProminent)
                        .help(scene.fade > 0 ? "Fade the lights to \(scene.name) over \(fadeText(scene.fade))" : "Cut the lights to \(scene.name)")
                }
            }
            .confirmationDialog("Delete \(scene.name)?", isPresented: $deleting) {
                Button("Delete \(scene.name)", role: .destructive) {
                    dismiss()
                    fleet.deleteScene(id)
                }
            }
        }
    }
}
