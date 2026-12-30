import Foundation

/// What we know about a recorder at one moment, stamped with our own clock (seconds).
/// The health verdict is a pure function of this, so it can be replayed from capture logs.
struct RecorderObservation {
    /// When the last device-originated status arrived.
    var statusAt: Double?
    var status = RecorderStatus()
    /// When `status.elapsed` last moved forward by about the time that passed on our clock.
    /// Jumps (back to an old value, or far ahead) don't count.
    var elapsedAdvancedAt: Double?
    /// When the status first showed REC for this take.
    var recordingSeenAt: Double?
    /// This recorder has the audio stream now (the one stream goes round the recorders).
    var audioExpected = false
    /// When it was given the stream. nil counts as long ago (replays).
    var audioAskedAt: Double?
    var audioAt: Double?
    /// The last finished audio check, and when the status meter last showed sound.
    var lastCheck: AudioCheck?
    var soundAt: Double?
    /// When the meter last read full scale.
    var clippedAt: Double?
    /// The block level has been below `Health.noSignalDB` since then.
    var quietSince: Double?
    var batteryBars: Int?
    /// Audio packets lost over the last minute, percent.
    var lossPercent = 0.0
    /// Alarms not yet acknowledged by the operator (uncommanded changes, failed commands).
    var alerts: [String] = []
    /// Warnings the operator has acknowledged (`Health.key`), left out until they come back.
    var acknowledged: Set<String> = []
    /// The unit's date and time when it is more than two minutes off the Mac's (the 2025-01-01 reset).
    var clockWrong: String?
}

/// One turn of the audio stream on a recorder, checked twice before it counts as a failure.
struct AudioCheck: Equatable {
    /// When the turn ended.
    let at: Double
    /// Something above `Health.noSignalDB` was heard.
    let signal: Bool
    /// Enough audio arrived to judge. False: the stream never started in two turns running.
    var arrived = true
}

struct Health: Equatable {
    enum Verdict: Equatable {
        /// Nothing heard from the unit yet.
        case waiting
        /// No status for `lostAfter(recording:)` seconds.
        case lost(wasRecording: Bool)
        /// REC, remaining above zero, and elapsed advancing against our clock.
        case recording
        /// REC seen, elapsed not yet seen advancing. Becomes `recording` or `stalled` within `elapsedGrace`.
        case checking
        /// The unit says REC but the evidence says it isn't writing.
        case stalled(String)
        case stopped
        case other(RecordState)
    }

    enum Severity: Int, Comparable {
        case ok, warning, alarm
        static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }

    var verdict: Verdict
    /// Seconds since the last status, nil if none.
    var age: Double?
    /// Unacknowledged alerts first, then current warnings.
    var warnings: [String]
    var alertTexts: [String] = []
    /// Still true, but acknowledged by the operator: no colour, mentioned quietly.
    var acknowledged: [String] = []
    var severity: Severity

    /// What the operator can acknowledge. Not a recording that can't be verified or a unit that has
    /// gone quiet: those stay until they are put right.
    var clearable: [String] { warnings.filter { !$0.hasPrefix("Status ") } }

    /// A warning without the figures in it, which change while it is the same warning.
    static func key(_ warning: String) -> String { warning.hasPrefix("Monitor dropouts") ? "Monitor dropouts" : warning }

    var isStale: Bool { (age ?? .infinity) > Self.staleAfter }

    /// Units are read once a second and some reads are lost, so one slow patch is not a problem
    /// (owner, 29 Dec 2026: calmer warnings; these were 5 and 10 s at 4 reads a second).
    static let staleAfter = 15.0
    /// Sooner for a microphone that was recording: a take is at risk (owner, 29 Dec 2026). The longest
    /// gaps seen with nothing wrong are 3.6 s in use and 8 s around a sync.
    static func lostAfter(recording: Bool) -> Double { recording ? 15 : 30 }
    /// Recent enough to act on: a sync splits a rolling recorder's file, so a unit not heard from
    /// for this long counts as maybe rolling, however calm its card.
    static let sureFor = 5.0
    /// Elapsed counts whole seconds and status comes once a second, so allow one missed step.
    static let elapsedGrace = 2.5
    /// Below this for `noSignalFor` seconds is "no signal". Unplugged read -94 dBFS and a quiet
    /// room -78 at +18 dB gain (session 12); at lower gain the room gets closer to the floor.
    static let noSignalDB: Float = -88
    static let noSignalFor = 2.0
    static let audioStaleAfter = 2.0
    /// A problem on the stream is reported once it has lasted this long, which is two looks of
    /// an audio check: a quiet moment or a slow start is not a fault (owner: check twice before
    /// reporting). The check's own double look reports at the same point.
    static let audioProblemAfter = 20.0
    /// The status meter reads 60 dB below full scale at most; above this is sound, not floor.
    static let meterSoundDB: Float = -57
    static let lossWarnPercent = 1.0
    /// The meter at or above this is clipping: the unit has no clip flag, only a peak of 0 dBFS
    /// (read from decompiled code; not yet driven that hard on hardware).
    static let clipDB: Float = -1
    /// "Clipping" stays up this long after the last full-scale reading, so it holds steady
    /// through loud speech instead of blinking.
    static let clipShownFor = 30.0

    static func assess(_ o: RecorderObservation, now: Double) -> Health {
        let age = o.statusAt.map { now - $0 }
        var warnings: [String] = []
        var acknowledged: [String] = []
        var severity = Severity.ok
        func warn(_ text: String, _ level: Severity = .warning) {
            if o.acknowledged.contains(key(text)) { acknowledged.append(text); return }
            warnings.append(text)
            severity = max(severity, level)
        }

        let verdict: Verdict
        let recording = o.status.state == .recording, lostAfter = lostAfter(recording: recording)
        if let statusAt = o.statusAt, let age {
            if age > lostAfter {
                verdict = .lost(wasRecording: recording)
            } else if recording {
                // Judge against the time of the status itself, so a late status reads as stale, not stalled.
                let start = o.recordingSeenAt ?? statusAt
                let advanced = o.elapsedAdvancedAt.flatMap { $0 >= start ? $0 : nil }
                if o.status.remaining == 0 {
                    verdict = .stalled("No recording time left: card missing or full")
                } else if let advanced, statusAt - advanced <= elapsedGrace {
                    verdict = .recording
                } else if advanced == nil, statusAt - start <= elapsedGrace {
                    verdict = .checking
                } else {
                    verdict = .stalled("Elapsed not advancing (at \(clockText(o.status.elapsed)))")
                }
            } else if o.status.state.isIdle {
                verdict = .stopped
            } else {
                verdict = .other(o.status.state)
            }
            if age > staleAfter, age <= lostAfter { warnings.append("Status \(Int(age)) s old") }
        } else {
            verdict = .waiting
        }

        switch verdict {
        case .stalled, .lost(wasRecording: true): severity = .alarm
        case .lost: severity = .warning
        default: break
        }

        let noSignal = verdict == .recording ? Severity.alarm : .warning
        // The same two warnings whether they come from the stream now or from the last check,
        // so they hold steady as the stream comes and goes.
        let streaming = o.audioExpected && o.audioAt.map { now - $0 <= audioStaleAfter } == true
        let checkStands = o.lastCheck.map { $0.at > (o.soundAt ?? -.infinity) } ?? false
        if streaming, o.quietSince == nil {
            // Signal on the stream right now.
        } else if streaming, let quiet = o.quietSince, now - quiet >= audioProblemAfter {
            warn("No signal", noSignal)
        } else if o.audioExpected, !streaming, now - (o.audioAskedAt ?? -.infinity) >= audioProblemAfter {
            warn("No monitor audio")
        } else if let c = o.lastCheck, !c.arrived {
            // Stays until a later check gets audio.
            warn("No monitor audio")
        } else if let c = o.lastCheck, !c.signal, checkStands {
            // Stays until a later check hears signal or the meter shows sound.
            warn("No signal", noSignal)
        }
        if let c = o.clippedAt, now - c <= clipShownFor { warn("Clipping: the level hit full scale") }
        if let bars = o.batteryBars, bars <= 1 { warn("Battery low") }
        if let c = o.clockWrong { warn("Clock wrong: \(c); file dates will be wrong") }
        if o.lossPercent >= lossWarnPercent { warn(String(format: "Monitor dropouts %.1f%% (stream only, not the recording)", o.lossPercent)) }
        if !o.alerts.isEmpty { severity = .alarm }
        if age.map({ $0 > staleAfter }) == true { severity = max(severity, .warning) }

        return Health(verdict: verdict, age: age, warnings: o.alerts + warnings, alertTexts: o.alerts, acknowledged: acknowledged, severity: severity)
    }
}

/// A card's one line about its unit: "Normal operation · reported 2 s ago", or the problem.
struct ReportLine: Equatable {
    var text: String
    var severity: Health.Severity
    /// Problems past the one in `text`.
    var others: [String] = []

    init(_ h: Health, link: LinkPhase, staleAfter: Double = Health.staleAfter) {
        guard let age = h.age else {
            text = "\(link.text) · no report yet"
            severity = .ok
            others = h.warnings
            return
        }
        let reported = age < 1.5 ? "reported just now" : "reported \(ageText(age))"
        var problems = h.warnings.filter { !$0.hasPrefix("Status ") }
            .map { $0 == "No signal" && link != .streaming ? "No signal at last audio check" : $0 }
        // Not "Normal operation" while a problem is only acknowledged.
        let quiet = h.acknowledged.isEmpty ? nil : h.acknowledged.map(Health.key).joined(separator: ", ") + " (acknowledged)"
        let silent = age > staleAfter ? "No report for \(age < 120 ? "\(Int(age)) s" : "\(Int(age / 60)) min")" : nil
        if case .stalled = h.verdict { problems.insert("Recording not verified", at: 0) }
        if let silent {
            text = silent
            others = problems
        } else if let first = problems.first {
            text = "\(first) · \(reported)"
            others = Array(problems.dropFirst())
        } else {
            text = "\(h.verdict == .checking ? "Checking the recording" : quiet ?? "Normal operation") · \(reported)"
        }
        severity = h.severity
    }

    /// For a timecode box, which has only its age to go by.
    init(age: Double?, link: LinkPhase) {
        self.init(Health(verdict: age == nil ? .waiting : .stopped, age: age, warnings: [],
                         severity: TimecodeBox.severity(age: age)), link: link, staleAfter: TimecodeBox.staleAfter)
    }
}

/// `h:mm:ss`, or `m:ss` under an hour.
func clockText(_ seconds: Int) -> String {
    let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

/// Recording time left on a card, to the minute (owner, 29 Dec 2026): `56 h 03 min`, or `42 min`
/// under an hour. Rounded down.
func cardTimeText(_ seconds: Int) -> String {
    let h = seconds / 3600, m = seconds / 60 % 60
    if h > 0 { return String(format: "%d h %02d min", h, m) }
    return seconds > 0 && m == 0 ? "under 1 min" : "\(m) min"
}
