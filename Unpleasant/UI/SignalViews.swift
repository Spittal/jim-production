import AVFoundation
import SwiftUI

/// The unit's own meter, dBFS from its floor (-60) to 0. It covers the readings there are, from a
/// minute when the app has just opened out to 5 minutes on a card and an hour on the page. Each reading is held
/// until the next. Where readings stopped the line breaks: a level nobody read isn't drawn.
struct SignalGraph: View {
    let recorder: Recorder
    /// dB and time labels (the detail view).
    var showScale = false
    @Environment(Fleet.self) private var fleet

    private static let floor: Float = -60
    /// The longest stretch shown: 5 minutes on a card, an hour on the page (owner).
    private var most: Double { showScale ? SignalHistory.span : SignalHistory.cardSpan }

    var body: some View {
        // Redrawn often enough that the line glides: 30 times a second when zoomed in, once a
        // second at an hour, where it moves a point every ten seconds or so.
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            let span = recorder.signal.shown(now: fleet.now(), most: most)
            let frame = min(max(0.1 * span / (showScale ? 700 : 280), 1.0 / 30), 1)
            TimelineView(.animation(minimumInterval: frame)) { _ in graph }
        }
        .background(.fill.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
        .clipShape(.rect(cornerRadius: 8, style: .continuous))
        .accessibilityLabel("Low res input signal")
    }

    private var graph: some View {
            let clock = fleet.now()
            let bin = SignalHistory.bin(for: recorder.signal.shown(now: clock, most: most) / (showScale ? 2 : 1))
            // Drawn a little behind the clock, so a step and the curve into it are settled before
            // they slide in at the right edge. What is on screen only moves, it never changes.
            let now = clock - SignalHistory.lag(bin: bin)
            let span = recorder.signal.shown(now: now, most: most)
            let runs = recorder.signal.runs(now: clock, over: span + SignalHistory.margin, bin: bin)
            return Canvas { ctx, size in
                grid(ctx, size)
                func point(_ t: Double, _ db: Float) -> CGPoint {
                    CGPoint(x: size.width * CGFloat(1 - (now - t) / span),
                            y: 1.5 + (size.height - 3) * CGFloat(min(max(db, Self.floor), 0) / Self.floor))
                }
                for run in runs {
                    guard let first = run.first, let last = run.last else { continue }
                    var line = Path()
                    line.move(to: point(first.from, first.db))
                    // Each level is held, with a short curve into the next instead of a square step.
                    for (s, next) in zip(run, run.dropFirst()) {
                        let a = point(s.to, s.db), b = point(s.to, next.db)
                        let half = min(5, (a.x - point(s.from, 0).x) / 2, (point(next.to, 0).x - a.x) / 2)
                        line.addLine(to: CGPoint(x: a.x - half, y: a.y))
                        line.addCurve(to: CGPoint(x: b.x + half, y: b.y), control1: a, control2: b)
                    }
                    line.addLine(to: point(last.to, last.db))
                    var area = line
                    area.addLine(to: CGPoint(x: point(last.to, 0).x, y: size.height))
                    area.addLine(to: CGPoint(x: point(first.from, 0).x, y: size.height))
                    area.closeSubpath()
                    ctx.fill(area, with: .color(Theme.wave.opacity(0.18)))
                    ctx.stroke(line, with: .color(Theme.wave), style: StrokeStyle(lineWidth: showScale ? 1.5 : 1.2, lineJoin: .round))
                }
                labels(ctx, size, span)
            }
            .overlay {
                if runs.isEmpty { Text("No readings yet").font(Theme.labelFont).foregroundStyle(Theme.textDim) }
            }
    }

    private func y(_ db: Float, _ size: CGSize) -> CGFloat { 1.5 + (size.height - 3) * CGFloat(db / Self.floor) }

    private func grid(_ ctx: GraphicsContext, _ size: CGSize) {
        for quarter in 1..<4 {
            ctx.fill(Path(CGRect(x: size.width * CGFloat(quarter) / 4, y: 0, width: 0.5, height: size.height)), with: .color(.secondary.opacity(0.2)))
        }
        guard showScale else { return }
        for (db, colour) in [(Float(-6), Theme.error), (-18, .yellow), (-40, .secondary)] {
            ctx.fill(Path(CGRect(x: 0, y: y(db, size), width: size.width, height: 0.5)), with: .color(colour.opacity(0.5)))
        }
    }

    private func labels(_ ctx: GraphicsContext, _ size: CGSize, _ span: Double) {
        func text(_ s: String) -> Text { Text(s).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary) }
        guard showScale else { return }
        ctx.draw(text(spanText(span) + " ago"), at: CGPoint(x: 4, y: size.height - 3), anchor: .bottomLeading)
        ctx.draw(text(spanText(span / 2) + " ago"), at: CGPoint(x: size.width / 2, y: size.height - 3), anchor: .bottom)
        ctx.draw(text("now"), at: CGPoint(x: size.width - 4, y: size.height - 3), anchor: .bottomTrailing)
        for db in [Float(-6), -18, -40] {
            ctx.draw(text("\(Int(db)) dBFS"), at: CGPoint(x: 4, y: y(db, size) + 1), anchor: .topLeading)
        }
    }
}

/// "60 s", "2 min", "2.5 min", "60 min".
private func spanText(_ s: Double) -> String {
    if s < 120 { return "\(Int(s)) s" }
    return s < 600 ? "\((s / 60).formatted(.number.precision(.fractionLength(0...1)))) min" : "\(Int(s / 60)) min"
}

/// The card's one graph space. Signal, or, while the stream is on this
/// microphone, its live waveform, named for what they are. Both are the same height, so
/// the cards don't jump each time a check starts.
struct CardAudio: View {
    let recorder: Recorder
    @Environment(Fleet.self) private var fleet

    var body: some View {
        let use = fleet.streamUse(recorder)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if let use {
                    Label(title(use), systemImage: use == .check ? "waveform.badge.magnifyingglass" : "headphones")
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Theme.accent, in: .capsule)
                } else {
                    Text("Low Res Input Signal").foregroundStyle(Theme.textDim)
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 5)) { _ in
                        Text("last " + spanText(recorder.signal.shown(now: fleet.now(), most: SignalHistory.cardSpan))).foregroundStyle(Theme.textDim)
                    }
                }
            }
            .font(Theme.labelFont)
            .frame(height: 18)
            Group {
                if use != nil {
                    WaveformView(recorder: recorder, seconds: 10)
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.accent, lineWidth: 1.5))
                        .transition(.opacity)
                } else {
                    SignalGraph(recorder: recorder).transition(.opacity)
                }
            }
            .frame(height: 64)
        }
        .animation(.smooth(duration: 0.4), value: use)
    }

    private func title(_ use: Fleet.StreamUse) -> String {
        let what = use == .check ? "Automated audio check" : use == .listening ? "Listening" : "Live audio"
        return recorder.link == .streaming ? what : what + " · connecting"
    }
}

/// "Last automated audio check 6 min ago · signal", which opens to show that check's waveform.
struct LastCheckRow: View {
    let recorder: Recorder
    @State private var open = false

    var body: some View {
        if let c = recorder.checks.checks.first {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0))
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text("\(c.live == true ? "Last live audio" : "Last automated audio check") \(ageText(max(0, -c.date.timeIntervalSinceNow))) · \(c.result)")
                    }
                }
                .font(Theme.labelFont)
                .foregroundStyle(c.signal || recorder.acknowledged[c.arrived ? "No signal" : "No monitor audio"] != nil ? Theme.textDim : Theme.warning)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                // The card around it is a link to the page: this row takes its own clicks.
                .highPriorityGesture(TapGesture().onEnded { withAnimation(.snappy) { open.toggle() } })
                .accessibilityAddTraits(.isButton)
                if open { CheckWaveform(check: c).frame(height: 44) }
            }
        } else {
            Text("No automated audio check yet").font(Theme.labelFont).foregroundStyle(Theme.textDim)
        }
    }
}

/// A finished check's waveform, on the live waveform's dB scale.
struct CheckWaveform: View {
    let check: SavedCheck
    /// While it plays: how far through it is, 0 to 1, for the playhead.
    var progress: (() -> Double)?

    var body: some View {
        Canvas { ctx, size in
            let mid = size.height / 2
            ctx.fill(Path(CGRect(x: 0, y: mid, width: size.width, height: 0.5)), with: .color(Theme.textDim.opacity(0.4)))
            guard !check.low.isEmpty else { return }
            // In pairs, as one smooth outline like the live one.
            let step = 2, w = size.width / CGFloat(check.low.count)
            let points = stride(from: 0, to: check.low.count, by: step).map { i in
                let part = i..<min(i + step, check.low.count)
                return WaveformView.Point(x: (CGFloat(i) + CGFloat(part.count) / 2) * w,
                                          up: max(WaveformView.scale(check.high[part].max()!) * mid, 0.5),
                                          down: max(WaveformView.scale(-check.low[part].min()!) * mid, 0.5))
            }
            let body = WaveformView.outline(points, mid: mid)
            ctx.fill(body, with: .color(Theme.wave))
        }
        .overlay {
            if check.low.isEmpty { Text("No audio arrived").font(Theme.labelFont).foregroundStyle(Theme.textDim) }
        }
        .overlay {
            if let progress {
                TimelineView(.animation) { _ in
                    let at = progress()
                    GeometryReader { g in
                        Capsule().fill(Theme.text).frame(width: 2).offset(x: at * (g.size.width - 2))
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .background(.fill.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
        .accessibilityLabel("Waveform of the audio check")
    }
}

/// The microphone's last 10 audio checks and opened streams, each with its waveform and a button to play it.
struct CheckHistorySection: View {
    let recorder: Recorder
    @State private var player = CheckPlayer()

    var body: some View {
        Section {
            if recorder.checks.checks.isEmpty { Text("No automated audio check yet").foregroundStyle(.secondary) }
            ForEach(recorder.checks.checks) { c in
                let url = recorder.checks.url(c)
                HStack(spacing: 12) {
                    Button(player.playing == c.id ? "Stop" : "Play", systemImage: player.playing == c.id ? "stop.fill" : "play.fill") {
                        if let url { player.toggle(c.id, url) }
                    }
                    .labelStyle(.iconOnly)
                    .disabled(url == nil)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.date.formatted(date: .abbreviated, time: .standard)).monospacedDigit()
                        Text((c.live == true ? "Live stream: " : "Automated audio check: ")
                             + (c.arrived ? String(format: "%@, loudest %.0f dBFS, %@", c.result, c.loudest, clockText(Int(c.seconds.rounded()))) : c.result))
                            .font(.caption).foregroundStyle(c.signal ? Theme.textDim : Theme.warning)
                    }
                    .frame(width: 190, alignment: .leading)
                    CheckWaveform(check: c, progress: player.playing == c.id ? { player.progress } : nil).frame(height: 40)
                }
                .contextMenu {
                    if let url { Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                }
            }
            if let problem = player.problem { Text(problem).foregroundStyle(Theme.warning) }
        } header: {
            Text("Audio Checks, Last \(CheckArchive.keep)")
        } footer: {
            Text("The sound is the Bluetooth monitor stream, not the recording on the card. The live stream on this page is added when you leave it, up to its first \(Int(Recorder.liveMost / 60)) minutes.")
        }
        .onDisappear { player.stop() }
    }
}

/// Plays a saved check, one at a time.
@Observable
final class CheckPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var playing: UUID?
    private(set) var problem: String?
    @ObservationIgnored private var player: AVAudioPlayer?

    /// How far through the sound playing now is, 0 to 1, from the player itself.
    var progress: Double {
        guard let player, player.duration > 0 else { return 0 }
        return min(1, player.currentTime / player.duration)
    }

    func toggle(_ id: UUID, _ url: URL) {
        let same = playing == id
        stop()
        guard !same else { return }
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            guard p.play() else { problem = "Can't play \(url.lastPathComponent)"; return }
            player = p
            playing = id
            problem = nil
        } catch {
            problem = "Can't play \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func stop() {
        player?.stop()
        player = nil
        playing = nil
    }

    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully: Bool) {
        if p === player { stop() }
    }
}
