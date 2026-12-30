import Foundation

/// The last hour of a recorder's own meter readings, dBFS (-60 is the meter's floor), one from
/// each status read. In memory only: it starts empty when the app opens. Hot data: not observed,
/// drawn by a TimelineView.
final class SignalHistory {
    static let span = 3600.0
    /// The most a card shows.
    static let cardSpan = 300.0
    /// Kept and drawn beyond the left edge, so the line runs off it instead of ending just inside.
    static let margin = 60.0

    /// The shortest stretch of time the graph shows.
    static let startSpan = 60.0

    /// Seconds the graph covers: a minute at first, then all the readings there are, up to
    /// `most`. It only widens, so the scale never jumps.
    func shown(now: Double, most: Double = span) -> Double {
        guard let first = readings.first else { return Self.startSpan }
        return min(max(now - first.t, Self.startSpan), most)
    }

    /// Seconds per step for a small graph covering `span`: about 360 steps, in round sizes so the
    /// steps stay put between redraws.
    static func bin(for span: Double) -> Double {
        [2, 5].first { $0 * 360 >= span } ?? 10
    }

    /// How far behind the clock the graph is drawn: a whole step, and half of the next for the curve.
    static func lag(bin: Double) -> Double { bin * 1.5 + 0.5 }

    /// A stretch over which one level is held.
    struct Step: Equatable {
        var from: Double
        var to: Double
        var db: Float
    }

    private(set) var readings: [(t: Double, db: Float)] = []

    func add(_ db: Float, at t: Double) {
        readings.append((t, db))
        // Trimmed a minute's worth at a time: removing from the front of an array moves the rest.
        if let first = readings.first, t - first.t > Self.span + 2 * Self.margin {
            readings.removeFirst(readings.firstIndex { t - $0.t <= Self.span + Self.margin } ?? 0)
        }
    }

    /// The line to draw: runs of steps, each reading held until the next. A silence longer than
    /// `hold` ends the run `hold` seconds after its last reading: a level nobody read must not
    /// look like one. With `bin`, one step per `bin` seconds, at the loudest reading in it, so
    /// short peaks still show on a small graph. Bins sit on fixed times, so the line doesn't
    /// shimmer as it moves.
    func runs(now: Double, over: Double = span, bin: Double = 0, hold: Double = Health.staleAfter) -> [[Step]] {
        var runs: [[Step]] = []
        var run: [Step] = []
        var last: Double?
        for r in readings where r.t >= now - over && r.t <= now {
            if let l = last, r.t - l > hold {
                run[run.count - 1].to = l + hold
                runs.append(run)
                run = []
            }
            last = r.t
            let start = bin > 0 ? (r.t / bin).rounded(.down) * bin : r.t
            if let open = run.last, bin > 0, start <= open.from {
                run[run.count - 1].db = max(open.db, r.db)
            } else {
                let from = run.isEmpty ? r.t : start
                if !run.isEmpty { run[run.count - 1].to = from }
                run.append(Step(from: from, to: from, db: r.db))
            }
        }
        if let l = last {
            run[run.count - 1].to = min(now, l + hold)
            runs.append(run)
        }
        return runs
    }
}
