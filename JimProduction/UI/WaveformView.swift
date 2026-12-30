import SwiftUI

/// The last few seconds of a recorder's monitor stream as a level envelope (each 20 ms packet's
/// min and max) on a dB scale, -84 to 0 dBFS from the centre line out, so room tone shows as a
/// thin band and speech as tall peaks. The x axis is time on our clock: it scrolls smoothly at
/// display rate, drawn `WaveformRing.delay` behind arrival so Bluetooth's bursts come out even.
/// When audio stops, the trace scrolls away and leaves empty space at the right, rather than
/// freezing. The outline is smoothed and joins across up to `bridge` seconds of lost packets (the
/// owner's choice: this shows that sound is there; losses are counted on the page). Longer losses
/// leave a gap; clipped audio is red. Until a stream's first audio, a grey ripple fills the space:
/// it is decoration, drawn in no colour that sound uses, and the audio slides in after it.
struct WaveformView: View {
    let recorder: Recorder
    @Environment(Fleet.self) private var fleet
    var seconds = 30.0
    /// Draw dB guide lines with labels (the detail view's large waveform).
    var showScale = false

    var body: some View {
        TimelineView(.animation) { _ in
            let now = fleet.now()
            let silentFor = recorder.audioAt.map { now - $0 }
            ZStack {
                let live = silentFor.map { $0 <= Health.audioStaleAfter } ?? false
                Canvas { ctx, size in
                    grid(ctx, size, now: now)
                    draw(ctx, size, now: now)
                    if showScale { scaleLabels(ctx, size) }
                }
                if let note = overlay(silentFor, now: now, live: live) {
                    Text(note).font(Theme.labelFont).foregroundStyle(Theme.textDim)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.regularMaterial, in: .capsule)
                }
            }
        }
        .background(.fill.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
        .clipShape(.rect(cornerRadius: 8, style: .continuous))
    }

    /// What the empty or flat trace means, in words.
    private func overlay(_ silentFor: Double?, now: Double, live: Bool) -> String? {
        guard recorder.link == .streaming || recorder.link == .commanding else {
            return fleet.streamUse(recorder) == nil ? "No audio" : "Connecting…"
        }
        guard let s = silentFor else { return "Connecting…" }
        if !live { return "Not streaming for \(Int(s)) s" }
        if let quiet = recorder.quietSince, now - quiet >= Health.noSignalFor { return "Streaming · no signal" }
        return nil
    }

    /// A faint line at every whole second (stronger every five) that scrolls with time, so the view
    /// always moves, audio or not; fixed labels at the edges (and the middle of a 10 s view) say how
    /// long ago that is. With `showScale`, guides at -20, -40 and -60 dBFS.
    private func grid(_ ctx: GraphicsContext, _ size: CGSize, now: Double) {
        let mid = size.height / 2
        let right = now - WaveformRing.delay
        let perSecond = size.width / CGFloat(seconds)
        let label = { (text: String) in Text(text).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary) }
        // A line every 1, 5 or 10 s depending on the span; every 5th, 10th or 30th second stronger.
        let (step, strongEvery) = seconds <= 10 ? (1.0, 5) : seconds <= 30 ? (5.0, 10) : (10.0, 30)
        var t = (right / step).rounded(.down) * step
        while t > right - seconds {
            let x = size.width - CGFloat(right - t) * perSecond
            let strong = Int(t) % strongEvery == 0
            ctx.fill(Path(CGRect(x: x, y: 0, width: 0.5, height: size.height)),
                     with: .color(.secondary.opacity(strong ? 0.4 : 0.16)))
            t -= step
        }
        ctx.draw(label("\(Int(seconds)) s ago"), at: CGPoint(x: 4, y: size.height - 3), anchor: .bottomLeading)
        if seconds >= 10 {
            ctx.draw(label("\(Int(seconds / 2)) s ago"), at: CGPoint(x: size.width / 2, y: size.height - 3), anchor: .bottom)
        }
        ctx.draw(label("now"), at: CGPoint(x: size.width - 4, y: size.height - 3), anchor: .bottomTrailing)
        guard showScale else { return }
        for db in Self.guides {
            let off = Self.scale(pow(10, db / 20)) * mid
            for y in [mid - off, mid + off] {
                ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 0.5)), with: .color(.secondary.opacity(0.25)))
            }
        }
    }

    private static let guides: [Float] = [-20, -40, -60]

    /// The dB labels, drawn over the trace so a loud signal can't hide them.
    private func scaleLabels(_ ctx: GraphicsContext, _ size: CGSize) {
        let mid = size.height / 2
        let label = { (text: String) in Text(text).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary) }
        for db in Self.guides {
            let off = Self.scale(pow(10, db / 20)) * mid
            // Under its line, so -20 clears the 0 dBFS label at the top.
            let at = CGPoint(x: size.width - 4, y: mid - off + 1)
            let text = ctx.resolve(label("\(Int(db)) dB"))
            let box = text.measure(in: size)
            ctx.fill(Path(roundedRect: CGRect(x: at.x - box.width - 2, y: at.y, width: box.width + 4, height: box.height), cornerRadius: 3),
                     with: .color(Color(nsColor: .windowBackgroundColor).opacity(0.75)))
            ctx.draw(text, at: at, anchor: .topTrailing)
        }
        ctx.draw(label("0 dBFS"), at: CGPoint(x: size.width - 4, y: 2), anchor: .topTrailing)
    }

    struct Point { var x, up, down: CGFloat }

    /// The longest loss the outline is drawn straight across.
    private static let bridge = 0.2

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, now: Double) {
        let right = now - WaveformRing.delay, left = right - seconds
        let mid = size.height / 2
        let perSecond = size.width / CGFloat(seconds)
        ctx.fill(Path(CGRect(x: 0, y: mid, width: size.width, height: 0.5)), with: .color(Theme.textDim.opacity(0.4)))

        // Packets are grouped by fixed moments, about 2.5 points wide, at the widest swing in each.
        // Fixed, so a group's shape never changes as it crosses the view.
        let slot = max(WaveformRing.period, (2.5 / Double(perSecond) / WaveformRing.period).rounded(.up) * WaveformRing.period)
        func x(_ t: Double) -> CGFloat { CGFloat(t - left) * perSecond }
        var runs: [[Point]] = [], run: [Point] = []
        var open: (slot: Double, low: Float, high: Float)?
        var clipped = Path()
        var lastSlot: Double?
        func close() {
            guard let o = open else { return }
            if let l = lastSlot, (o.slot - l) * slot > Self.bridge + slot { runs.append(run); run = [] }
            lastSlot = o.slot
            // At least a hairline, so a live but silent stream still shows as a trace.
            let p = Point(x: x((o.slot + 0.5) * slot), up: max(Self.scale(o.high) * mid, 0.5), down: max(Self.scale(-o.low) * mid, 0.5))
            run.append(p)
            if max(o.high, -o.low) > 0.97 {
                clipped.addRect(CGRect(x: p.x - CGFloat(slot) * perSecond / 2, y: mid - p.up, width: CGFloat(slot) * perSecond, height: p.up + p.down))
            }
        }
        // Everything that has arrived is used, though the last `delay` seconds are past the right
        // edge: that is what lets the trace slide in whole.
        let columns = recorder.waveform.columns(since: left - 2 * slot).filter { !$0.low.isNaN }
        for c in columns {
            let i = (c.t / slot).rounded(.down)
            if let o = open, o.slot == i {
                open = (i, min(o.low, c.low), max(o.high, c.high))
            } else {
                close()
                open = (i, c.low, c.high)
            }
        }
        // The last group may still be filling, but it is past the right edge.
        close()
        runs.append(run)

        // Waiting for the first audio of this stream.
        if fleet.streamUse(recorder) != nil, recorder.audioAt == nil || (columns.first.map { $0.t > left + slot } ?? false) {
            let end = columns.first.map { $0.t } ?? right + 1
            let step = 4 / Double(perSecond)
            var ripple: [Point] = []
            var t = (left / step).rounded(.down) * step
            while t < min(end, right + 2 * step) {
                // Two slow waves over each other, fading out as the audio nears.
                let h = mid * (0.13 + 0.07 * sin(t * 2.1) + 0.05 * sin(t * 5.3)) * CGFloat(min(1, max(0.05, (end - t) / 0.4)))
                ripple.append(Point(x: x(t), up: h, down: h))
                t += step
            }
            ctx.fill(Self.outline(ripple, mid: mid), with: .color(.secondary.opacity(0.35)))
        }
        for r in runs { ctx.fill(Self.outline(r, mid: mid), with: .color(Theme.wave)) }
        ctx.fill(clipped, with: .color(Theme.error))
    }

    /// One filled shape around the points, curved through the middle of each pair.
    static func outline(_ points: [Point], mid: CGFloat) -> Path {
        var p = Path()
        guard let first = points.first, let last = points.last else { return p }
        func side(_ pts: [CGPoint]) {
            for (a, b) in zip(pts, pts.dropFirst()) {
                p.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
            }
            p.addLine(to: pts[pts.count - 1])
        }
        p.move(to: CGPoint(x: first.x, y: mid - first.up))
        side(points.map { CGPoint(x: $0.x, y: mid - $0.up) })
        p.addLine(to: CGPoint(x: last.x, y: mid + last.down))
        side(points.reversed().map { CGPoint(x: $0.x, y: mid + $0.down) })
        p.closeSubpath()
        return p
    }

    static let floorDB: Float = -84

    /// 0 at `floorDB` and below, 1 at full scale.
    static func scale(_ v: Float) -> CGFloat {
        guard v > 0 else { return 0 }
        return CGFloat(max(0, (20 * log10(v) - floorDB) / -floorDB))
    }
}
