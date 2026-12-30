import Foundation

/// What a device's connection is doing, in words the operator can act on.
enum LinkPhase: Equatable {
    /// Not linked and not heard from: off, out of range, or held by another app.
    case notSeen
    /// No link of its own; status comes relayed through another unit.
    case relayed
    /// Our network id and its node id sent; waiting for it to advertise on our network.
    case joining(node: Int)
    case connecting(attempt: Int)
    /// Linked; finding the Deity services.
    case discovering
    /// Checking the unit is on our network.
    case identifying
    /// Reading settings, name, battery and card before streaming.
    case reading
    case streaming
    /// Linked and polled, without audio (timecode boxes).
    case polling
    /// Audio paused while a command is sent and read back.
    case commanding
    case failed(String)

    var text: String {
        switch self {
        case .notSeen: "Not seen"
        case .relayed: "Relayed"
        case .joining(let node): "Joining as node \(node)"
        case .connecting(let n): n > 1 ? "Reconnecting, attempt \(n)" : "Connecting"
        case .discovering: "Linked, setting up"
        case .identifying: "Checking network"
        case .reading: "Reading settings"
        case .streaming: "Streaming"
        case .polling: "Linked"
        case .commanding: "Sending command"
        case .failed(let why): why
        }
    }

    /// Can be asked something: linked, read through the mesh, or a link to it being made (it answered
    /// a moment ago). Whether it does answer is for the engine to find out and say.
    var canBeAsked: Bool {
        switch self {
        case .relayed, .connecting: true
        default: isLinked
        }
    }

    var isJoining: Bool { if case .joining = self { true } else { false } }

    var isLinked: Bool {
        switch self {
        case .discovering, .identifying, .reading, .streaming, .polling, .commanding: true
        default: false
        }
    }
}

/// A command sent and not yet confirmed by a status read back from the unit.
struct PendingRecord {
    let recording: Bool
}

/// Timecode offset from our clock: max over recent samples of (device timecode - receive time).
/// Delivery delay only makes a sample smaller, so the max is the least-delayed one. With 20 or
/// more samples this resolved well under a frame on hardware (finding 35); fewer read several
/// frames off (demo1.log with 8 samples showed synced units up to 6 frames apart).
/// The samples cover at least the last `window` seconds whatever the read rate, so the figure holds steady:
/// at 4 readings a second, 30 samples were only 8 s and the offset wandered by frames.
/// Samples are kept as the unit's own timecode and turned into seconds at the unit's frame rate
/// when asked, so a rate read after the first statuses still counts them right.
struct OffsetTracker {
    static let window = 30.0
    private var samples: [(at: Double, timecode: Timecode)] = []

    /// Where a command we sent puts it: shown at once, on the assumption that the unit does as it is
    /// told (owner, 29 Dec 2026), until readings take over.
    private var assumed: Double?
    /// Readings until then are from before the command took effect.
    private var settledAt = -Double.infinity
    /// Readings in a row that don't fit what is shown.
    private var strays: [(at: Double, timecode: Timecode)] = []
    /// Relayed readings arrive a little late, never early, and by less than this.
    static let stray = 0.5

    mutating func add(_ timecode: Timecode, at: Double, rate: FrameRate? = nil) {
        guard at >= settledAt else { return }
        // Two readings in a row that don't fit mean the timecode was changed, or a command didn't
        // take: believe them, not the old readings or the assumption.
        if let rate, let shown = best(rate), abs(rate.shortest(timecode.seconds(rate) - at - shown.offset)) > Self.stray {
            strays.append((at, timecode))
            if strays.count < 2 { return }
            samples = strays
            assumed = nil
            strays = []
            return
        }
        strays = []
        samples.append((at, timecode))
        // At a slow read rate, the last 30 samples however old (as on demo1.log).
        while samples.count > 30, at - samples[0].at > Self.window { samples.removeFirst() }
    }

    mutating func reset() { samples = []; strays = [] }

    mutating func assume(_ offset: Double, until: Double) {
        reset()
        assumed = offset
        settledAt = until
    }

    /// The command was read back: readings count from now.
    mutating func settle() { settledAt = -.infinity }

    /// The command failed: only readings count.
    mutating func forget() { reset(); assumed = nil; settle() }

    /// Readings taken since it was last reset, not counting what a command assumed.
    var readings: Int { samples.count }

    /// Seconds of timecode ahead of our clock. nil until there are enough samples to trust, or
    /// while the unit's frame rate is unknown. What a sync is verified by.
    func offset(_ rate: FrameRate?) -> Double? {
        guard let rate, samples.count >= 20 else { return nil }
        return samples.map { $0.timecode.seconds(rate) - $0.at }.max()
    }

    /// The best there is to show now: measured, else assumed from a command, else from the first
    /// readings. `sure` only when measured.
    func best(_ rate: FrameRate?) -> (offset: Double, sure: Bool)? {
        guard let rate else { return nil }
        if let o = offset(rate) { return (o, true) }
        return (assumed ?? samples.map { $0.timecode.seconds(rate) - $0.at }.max()).map { ($0, false) }
    }
}

/// Each direct link has its own fixed delivery delay, so live readings only resolve to about a
/// tenth of a second: units synced within one frame measured up to 0.15 s apart (demo1.log). This
/// catches unsynced or drifted units, not single frames. Shown in the reference unit's frames.
let syncTolerance = 0.24

/// How far a unit's timecode is from the reference unit's.
struct SyncReading {
    var seconds: Double
    /// The reference unit's rate.
    var rate: FrameRate
    /// Wider while either unit is still being measured: a first reading can be 0.3 s late.
    var tolerance = syncTolerance

    var frames: Double { seconds * rate.fps }
    var toleranceFrames: Double { tolerance * rate.fps }
    var withinTolerance: Bool { abs(seconds) <= tolerance }
}

/// The timecode to show: the unit's last reported value counted on locally at the unit's own
/// frame rate, put back to the unit's number on every read (owner's request, 18 Dec 2026). This is
/// the one place a device counter is extrapolated on screen, so it is bounded: it rolls only while
/// the last two reads differed (a Rec Run unit that isn't recording holds still), the unit's rate
/// is known, and the last read is fresh. Once the read is older than `freshFor` it shows
/// the unit's last real number, dimmed by the card. Hot data: read by the card's timeline.
final class TimecodeRoll {
    private(set) var read: Timecode?
    private(set) var readAt: Double?
    private(set) var running = false
    let freshFor: Double
    /// The same timecode for this long means the unit has stopped.
    static let holds = 2.5

    init(freshFor: Double = Health.staleAfter) { self.freshFor = freshFor }

    /// Readings until then are from before a command took effect.
    private var settledAt = -Double.infinity

    /// Shows what a command just sent makes the timecode, without waiting to read it.
    func assume(_ timecode: Timecode, at t: Double, until: Double) {
        read = timecode
        readAt = t
        running = true
        settledAt = until
    }

    func settle() { settledAt = -.infinity }

    func add(_ timecode: Timecode, at t: Double) {
        guard t >= settledAt else { return }
        // The same timecode again while running is a late copy of a reading already in (seen on
        // demo1.log), not a stopped unit: roll on from the first. Stopped once it holds for longer.
        if running, read == timecode, t - (readAt ?? t) < Self.holds { return }
        running = read.map { $0 != timecode } ?? false
        read = timecode
        readAt = t
    }

    func timecode(now: Double, rate: FrameRate?) -> Timecode? {
        guard let read, let readAt else { return nil }
        let age = now - readAt
        guard let rate, running, age >= 0, age <= freshFor else { return read }
        return read.adding(seconds: age, rate: rate)
    }
}

/// The recording time to show: counted on our clock, and moved only when a report from the unit says
/// it is wrong (owner, 29 Dec 2026). The unit sends whole seconds and reports arrive unevenly, so
/// showing each one as it came made the count stutter. For display only: whether the unit is recording
/// is judged on its own numbers (`Health`). Hot data: read by the card's timeline.
final class ElapsedRoll {
    /// Our clock when the take would have begun, by the report that arrived with the least delay.
    private var began: Double?
    private var readAt = -Double.infinity
    /// A report this far behind the count is not just late: the count goes back to it.
    static let slack = 2.0

    func add(_ status: RecorderStatus, at t: Double) {
        guard status.state == .recording else { began = nil; return }
        let start = t - Double(status.elapsed)
        began = began.map { start < $0 || start > $0 + Self.slack ? start : $0 } ?? start
        readAt = t
    }

    /// Whole seconds; nil when not recording. Holds still once the last report is over `sureFor` old.
    func seconds(now: Double) -> Int? {
        // A thousandth, so a report's own second isn't lost to rounding.
        began.map { Int(max(0, min(now, readAt + Health.sureFor) - $0 + 0.001)) }
    }
}

/// Recent min/max per 20 ms monitor packet, about 30 s of them; lost packets are NaN gaps. Hot data: not observed,
/// drawn by a TimelineView.
final class WaveformRing {
    let capacity: Int
    private var lows: [Float]
    private var highs: [Float]
    /// When each column's 20 ms of audio is drawn as having happened, on our clock.
    private var times: [Double]
    private var head = 0
    private(set) var count = 0
    private var lastTime: Double?

    /// One packet's audio.
    static let period = 0.02
    /// How far behind arrival the waveform is drawn. Bluetooth delivers packets in bursts; drawing
    /// this far back lets every column scroll in at an even 50 a second instead of in lurches.
    static let delay = 0.8

    init(capacity: Int = 1600) {
        self.capacity = capacity
        lows = .init(repeating: .nan, count: capacity)
        highs = .init(repeating: .nan, count: capacity)
        times = .init(repeating: -.infinity, count: capacity)
    }

    /// A packet arriving at `t`. It is placed one period after the previous one, kept within
    /// `delay` of its arrival so it is never drawn before it came, nor far behind it.
    func append(low: Float, high: Float, at t: Double) {
        let next = lastTime.map { $0 + Self.period } ?? t
        let when = min(max(next, t - Self.delay), t)
        lows[head] = low
        highs[head] = high
        times[head] = when
        lastTime = when
        head = (head + 1) % capacity
        count = min(count + 1, capacity)
    }

    /// Lost packets: gaps that take their place in time.
    func appendGap(_ n: Int, at t: Double) {
        for _ in 0..<min(n, capacity) { append(low: .nan, high: .nan, at: t) }
    }

    /// Columns from `since` on (our clock), oldest first. NaN levels are lost packets.
    func columns(since: Double) -> [(t: Double, low: Float, high: Float)] {
        var out: [(t: Double, low: Float, high: Float)] = []
        var back = 1
        while back <= count {
            let j = (head - back + capacity) % capacity
            guard times[j] >= since else { break }
            out.append((times[j], lows[j], highs[j]))
            back += 1
        }
        return out.reversed()
    }
}
