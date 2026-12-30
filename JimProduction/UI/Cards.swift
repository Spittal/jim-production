import SwiftUI

/// The verdict as a badge: what the operator most needs from across the room.
struct RecordBadge: View {
    let health: Health
    let elapsed: ElapsedRoll

    var body: some View {
        let (text, fg, bg) = look
        Group {
            if health.verdict == .recording {
                RollingElapsed(roll: elapsed) { Text("● REC \($0.map(clockText) ?? "")") }
            } else {
                Text(text)
            }
        }
            .font(Theme.stateFont)
            .monospacedDigit()
            .foregroundStyle(fg)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(bg, in: .capsule)
    }

    private var look: (String, Color, Color) {
        switch health.verdict {
        case .recording: return ("● REC", .white, Theme.recording)
        case .checking: return ("REC · Checking", .white, Theme.warning)
        case .stalled: return ("REC Not Verified", .white, Theme.error)
        // A unit can hang and go on recording unseen (session 19): say what it was last doing.
        case .lost(let was): return (was ? "No Contact · Was REC" : "No Contact · Was Stopped", was ? .white : Theme.textDim, was ? Theme.error : Theme.quietFill)
        case .stopped: return ("Stopped", Theme.textDim, Theme.quietFill)
        case .waiting: return ("Waiting", Theme.textDim, Theme.quietFill)
        case .other(let s): return (s.label, Theme.text, Theme.quietFill)
        }
    }
}

/// What a recorder we can no longer hear was last doing, from its last status, as read: the
/// elapsed time is not counted on locally ("Never extrapolate a counter").
struct LastStatusLine: View {
    let wall: Date
    let age: Double
    let status: RecorderStatus
    let wasRecording: Bool
    /// The unit's battery at its last reading. Empty (0 of 5) means it has most likely switched
    /// itself off, which is not the same as a unit that stopped answering (session 20: MIC 1
    /// and MIC 2 went silent at 0/5).
    var batteryBars: Int? = nil

    var body: some View {
        let when = wall.formatted(date: .omitted, time: .standard)
        let flat = batteryBars == 0
        let what = wasRecording
            ? "recording, \(clockText(status.elapsed)) in, \(cardTimeText(status.remaining)) card left. "
              + (flat ? "Its battery was empty, so it has probably switched off." : "It may still be recording; this app can't see it.")
            : "\(status.state.label.lowercased()). " + (flat ? "Its battery was empty, so it has probably switched off." : "It may have been started on the unit since.")
        Text("Last status \(when), \(ageText(age)): \(what)")
            .font(Theme.labelFont)
            .foregroundStyle(wasRecording ? Theme.error : Theme.textDim)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct BatteryView: View {
    let bars: Int?

    var body: some View {
        if let bars {
            let symbol = bars >= 6 ? "powerplug" : ["battery.0", "battery.25", "battery.25", "battery.50", "battery.75", "battery.100"][min(bars, 5)]
            Label("\(min(bars, 5))/5", systemImage: symbol)
                .font(Theme.labelFont)
                .foregroundStyle(bars <= 1 ? Theme.error : Theme.textDim)
        }
    }
}

/// Link state and data age, e.g. "Streaming · now", "Reconnecting, attempt 3 · 14 s ago".
struct LinkLine: View {
    let phase: LinkPhase
    let age: Double?

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(dot).frame(width: 6, height: 6)
            Text("\(phase.text) · \(ageText(age))")
        }
        .font(Theme.labelFont)
        .foregroundStyle(Theme.textDim)
        .lineLimit(1)
    }

    private var dot: Color {
        if (age ?? .infinity) > Health.staleAfter { return Theme.warning }
        return phase.isLinked || phase == .relayed ? Theme.good : Theme.textDim
    }
}

/// A card's status line. Plain while all is well.
struct ReportText: View {
    let line: ReportLine

    var body: some View {
        Text(line.text)
            .font(Theme.labelFont)
            .foregroundStyle(line.severity == .ok ? Theme.textDim : Theme.color(line.severity))
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct Field: View {
    let label: String
    let value: String
    var color = Theme.text

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(Theme.labelFont).foregroundStyle(Theme.textDim).textCase(.uppercase).lineLimit(1).fixedSize()
            Text(value).font(Theme.valueFont).foregroundStyle(color).lineLimit(1).fixedSize()
        }
    }
}

/// Beside the name of the unit the others' timecode is compared with.
struct ReferenceBadge: View {
    let mac: String
    @Environment(Fleet.self) private var fleet

    var body: some View {
        if fleet.library.timecodeReference == mac {
            Image(systemName: "clock.badge.checkmark.fill")
                .foregroundStyle(Theme.good)
                .help("Timecode reference: the others show their timecode in green when they match it, red when they don't")
                .accessibilityLabel("Timecode reference")
        }
    }
}

/// How far a unit's timecode is from the reference's, for its page.
struct SyncRow: View {
    let mac: String
    @Environment(Fleet.self) private var fleet

    var body: some View {
        let reference = fleet.library.timecodeReference
        LabeledContent {
            if reference == nil {
                Text("–")
            } else if reference == mac {
                Text("This is the reference")
            } else {
                let sync = syncText(fleet.sync(mac))
                Text(sync.0).foregroundStyle(sync.1)
            }
        } label: {
            Text("Sync")
            if let reference {
                Text("Live, against \(fleet.name(of: reference)); resolves about ±\(syncTolerance.formatted()) s")
            } else {
                Text("No timecode reference. Right-click a card to set one")
            }
        }
    }
}

/// A card's timecode: green in sync with the reference, red out of sync (owner, 29 Dec 2026), plain
/// when that isn't known: no reference, or no fresh reading of either.
func timecodeColor(_ sync: SyncReading?) -> Color {
    guard let sync else { return Theme.text }
    return sync.withinTolerance ? Theme.good : Theme.error
}

func syncText(_ sync: SyncReading?) -> (String, Color) {
    guard let sync else { return ("no fresh reading", Theme.textDim) }
    if sync.withinTolerance { return ("within \(Int(sync.toleranceFrames.rounded())) f", Theme.good) }
    let n = Int(sync.frames.rounded())
    return abs(sync.seconds) >= 10 ? (String(format: "%+.1f s", sync.seconds), Theme.error) : ("\(n > 0 ? "+" : "")\(n) f", Theme.error)
}

struct CardFrame<Content: View>: View {
    let severity: Health.Severity
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.fill.tertiary, in: Theme.cardShape)
            .overlay(Theme.cardShape.strokeBorder(Theme.color(severity), lineWidth: 2))
            .contentShape(Theme.cardShape)
    }
}

struct RecorderCard: View {
    let recorder: Recorder
    @Environment(Fleet.self) private var fleet

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let now = fleet.now()
            let health = recorder.health(now: now)
            CardFrame(severity: health.severity) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(recorder.name).font(Theme.titleFont).foregroundStyle(Theme.text)
                        ReferenceBadge(mac: recorder.id)
                        Spacer()
                        BatteryView(bars: recorder.batteryBars)
                    }
                    let line = ReportLine(health, link: recorder.link)
                    ReportText(line: line)
                    HStack {
                        RecordBadge(health: health, elapsed: recorder.elapsedRoll)
                        Spacer()
                        if recorder.pending != nil { ProgressView().controlSize(.small) }
                    }
                    if case .lost(let was) = health.verdict, let at = recorder.statusAt, let s = recorder.status {
                        LastStatusLine(wall: Date(timeIntervalSinceNow: at - now), age: now - at, status: s, wasRecording: was,
                                       batteryBars: recorder.batteryBars)
                    }
                    CardAudio(recorder: recorder)
                    HStack(alignment: .top, spacing: 14) {
                        let color = timecodeColor(fleet.sync(recorder.id))
                        RollingTimecode(roll: recorder.timecodeRoll, rate: recorder.frameRate) {
                            Field(label: "TIMECODE", value: $0?.text ?? "–", color: color)
                        }
                        Field(label: "CARD", value: recorder.status.map { cardTimeText($0.remaining) } ?? "–")
                        Field(label: "GAIN", value: recorder.gain.map { "\($0) dB" } ?? "–")
                    }
                    LastCheckRow(recorder: recorder)
                    if !line.others.isEmpty { WarningList(warnings: line.others, alerts: health.alertTexts) }
                }
            }
        }
    }
}

/// Redraws its content once a frame with the timecode rolled on to now (see `TimecodeRoll`).
struct RollingTimecode<Content: View>: View {
    let roll: TimecodeRoll
    let rate: FrameRate?
    @ViewBuilder let content: (Timecode?) -> Content
    @Environment(Fleet.self) private var fleet

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1 / (rate?.fps ?? 2))) { _ in
            content(roll.timecode(now: fleet.now(), rate: rate))
        }
    }
}

/// Redraws its content ten times a second with the recording time counted on to now (see `ElapsedRoll`).
struct RollingElapsed<Content: View>: View {
    let roll: ElapsedRoll
    @ViewBuilder let content: (Int?) -> Content
    @Environment(Fleet.self) private var fleet

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in content(roll.seconds(now: fleet.now())) }
    }
}

struct WarningList: View {
    let warnings: [String]
    let alerts: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(warnings, id: \.self) { w in
                Label(w, systemImage: alerts.contains(w) ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .font(Theme.labelFont)
                    .foregroundStyle(alerts.contains(w) ? Theme.error : Theme.warning)
            }
        }
    }
}

struct TimecodeCard: View {
    let box: TimecodeBox
    @Environment(Fleet.self) private var fleet

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let now = fleet.now()
            let age = box.age(now: now)
            let stale = (age ?? .infinity) > TimecodeBox.staleAfter
            CardFrame(severity: TimecodeBox.severity(age: age)) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(box.name).font(Theme.titleFont).foregroundStyle(Theme.text)
                        ReferenceBadge(mac: box.id)
                        Spacer()
                        BatteryView(bars: box.status?.batteryBars)
                    }
                    ReportText(line: ReportLine(age: age, link: box.link))
                    let color = timecodeColor(fleet.sync(box.id))
                    RollingTimecode(roll: box.timecodeRoll, rate: box.frameRate) { tc in
                        Text(tc?.text ?? "--:--:--:--")
                            .font(.system(size: 26, weight: .semibold).monospacedDigit())
                            .foregroundStyle(stale ? Theme.textDim : color)
                    }
                    HStack(spacing: 14) {
                        Field(label: "RATE", value: box.status?.frameRateText ?? "–")
                        Field(label: "USER BITS", value: box.status.map { GroupedText.pairs($0.userBitsText, separator: " ") } ?? "–")
                    }
                }
            }
        }
    }
}

struct LightCard: View {
    let light: Light
    @Environment(Fleet.self) private var fleet

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            CardFrame(severity: severity) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(light.name).font(Theme.titleFont).foregroundStyle(Theme.text)
                        Spacer()
                        if light.simulated {
                            Text("Mock").font(Theme.labelFont).foregroundStyle(Theme.textDim)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Theme.quietFill, in: .capsule)
                        }
                    }
                    Text([light.model?.text ?? "Model unknown", connection].joined(separator: " · "))
                        .font(Theme.labelFont).foregroundStyle(Theme.textDim)
                    if let s = light.state {
                        HStack(spacing: 10) {
                            LightSwatch(state: s, size: 28).opacity(light.ready ? 1 : 0.4)
                            Text(s.on ? "\(s.brightness)%" : "Off")
                                .font(.system(size: 26, weight: .semibold).monospacedDigit())
                                .foregroundStyle(s.on && light.ready ? Theme.text : Theme.textDim)
                            Spacer()
                        }
                        HStack(spacing: 14) {
                            Field(label: s.colour.label, value: s.colour.shortText)
                            Field(label: "SCENE", value: fleet.fade.map { "→ \($0.scene.name)" } ?? fleet.activeScene?.name ?? "–")
                            Field(label: "POWER", value: power.0, color: power.1)
                        }
                        // Neewer lights can't be read back: this is what we sent.
                        Text(footnote(s)).font(Theme.labelFont).foregroundStyle(Theme.textDim)
                    } else {
                        Text(unsetText).font(Theme.labelFont).foregroundStyle(Theme.textDim)
                    }
                }
            }
        }
    }

    private var severity: Health.Severity {
        if case .failed = light.link { return .warning }
        return .ok
    }

    private var connection: String {
        if light.link.isLinked || light.link != .notSeen { return light.link.text }
        return light.seenAt.map { "seen \(ageText(fleet.now() - $0))" } ?? "not seen"
    }

    /// Power as the light reports it, against what we sent.
    private var power: (String, Color) {
        guard let on = light.reportedOn else { return ("–", Theme.textDim) }
        let matches = light.delivered.map { $0.on == on } ?? true
        return (on ? "On" : "Standby", matches ? Theme.text : .orange)
    }

    private func footnote(_ s: LightState) -> String {
        if fleet.identifying.contains(light.id) { return "Flashing so it can be found…" }
        // Not what the light shows now: it may be off, or back from a power cut at its own setting.
        if !light.ready { return "Not linked. It will be set to this when it links" }
        if light.delivered != s { return "Sending…" }
        if light.simulated { return "Mock panel shows \(light.mockShows?.text ?? "nothing yet")" }
        return "Sent by this app; the light can't report brightness or colour"
    }

    private var unsetText: String {
        if light.model == nil { return "Model not recognised, so it isn't sent commands" }
        if light.ready { return "Never set here: pick a scene or set it on its page" }
        return "Not linked"
    }
}

extension LightColour {
    /// Card field label.
    var label: String {
        switch self {
        case .white: "TEMPERATURE"
        case .colour: "COLOUR"
        case .effect: "EFFECT"
        }
    }

    /// Card field value.
    var shortText: String {
        switch self {
        case .white(let k, 0): "\(k) K"
        case .white(let k, let gm): "\(k) K \(gm > 0 ? "+" : "")\(gm)"
        case .colour(let h, let s): "\(h)° \(s)%"
        case .effect(let e): e.name
        }
    }
}

/// Roughly the colour of white light at this temperature, for the swatch.
func kelvinColor(_ k: Int) -> Color {
    let f = Double(min(max(k, 2700), 6500) - 2700) / 3800
    return Color(red: 1, green: 0.72 + 0.26 * f, blue: 0.42 + 0.58 * f)
}

/// A dot in roughly the light's colour, dimmer for lower brightness. Effects show as a colour wheel
/// with sparkles; off is an empty dot.
struct LightSwatch: View {
    let state: LightState?
    var size: CGFloat = 14

    var body: some View {
        Circle()
            .fill(fill)
            .overlay(Circle().strokeBorder(.separator))
            .overlay {
                if let s = state, s.on, case .effect = s.colour {
                    Image(systemName: "sparkles").font(.system(size: size * 0.5)).foregroundStyle(.white)
                }
            }
            .frame(width: size, height: size)
    }

    private var fill: AnyShapeStyle {
        guard let s = state, s.on else { return AnyShapeStyle(Theme.quietFill) }
        let level = 0.35 + 0.65 * Double(s.brightness) / 100
        switch s.colour {
        case .white(let k, _): return AnyShapeStyle(kelvinColor(k).opacity(level))
        case .colour(let h, let sat): return AnyShapeStyle(Color(hue: Double(h) / 360, saturation: Double(sat) / 100, brightness: 1).opacity(level))
        case .effect: return AnyShapeStyle(AngularGradient(colors: [.red, .yellow, .green, .blue, .purple, .red], center: .center).opacity(level))
        }
    }
}

/// The scenes as buttons, the current one highlighted, and the fade in progress. Like the scene
/// tiles at the top of the Home app.
struct SceneBar: View {
    @Environment(Fleet.self) private var fleet
    @State private var deleting: LightScene?

    var body: some View {
        if !fleet.scenes.isEmpty {
            HStack(spacing: 10) {
                ForEach(Array(fleet.scenes.enumerated()), id: \.element.id) { i, scene in
                    let active = fleet.activeScene?.id == scene.id || fleet.fade?.scene.id == scene.id
                    Button { fleet.apply(scene) } label: {
                        // The checkmark says which is current without relying on colour.
                        Label(scene.name, systemImage: active ? "checkmark" : scene.symbol).frame(minWidth: 90)
                    }
                    .buttonStyle(active ? AnyPrimitiveButtonStyle(.borderedProminent) : AnyPrimitiveButtonStyle(.bordered))
                    .controlSize(.large)
                    .help(i < 9 ? "Fade to \(scene.name) (⌘\(i + 1)). Right-click to edit." : "Fade to \(scene.name). Right-click to edit.")
                    .contextMenu {
                        Button("Go to \(scene.name)", systemImage: "play.fill") { fleet.apply(scene) }
                        Button("Edit…", systemImage: "slider.horizontal.3") { fleet.editingScene = scene.id }
                        Button("Update from Lights", systemImage: "arrow.down.circle") { fleet.updateFromLights(scene.id) }
                        Divider()
                        Button("Delete \(scene.name)…", systemImage: "trash", role: .destructive) { deleting = scene }
                    }
                }
                if let f = fleet.fade {
                    TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                        ProgressView(value: min(1, (fleet.now() - f.startedAt) / f.duration)) {
                            Text("Fading to \(f.scene.name)").font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(width: 160)
                    }
                } else if fleet.activeScene == nil {
                    Text("Lights don't match a scene").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20).padding(.top, 8)
            .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: .constant(deleting != nil), presenting: deleting) { scene in
                Button("Delete \(scene.name)", role: .destructive) { fleet.deleteScene(scene.id); deleting = nil }
                Button("Cancel", role: .cancel) { deleting = nil }
            }
        }
    }
}

/// Lets a button switch between the bordered styles at run time.
struct AnyPrimitiveButtonStyle: PrimitiveButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: PrimitiveButtonStyle>(_ style: S) { make = { AnyView(Button($0).buttonStyle(style)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}
