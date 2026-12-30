import Foundation

/// A node's reply, relayed by the node a link is connected to:
/// `B5 1E net(3) node mac(3) reply(20) x`, reply = `hdr mask(2) data(14) error(2) sum`.
struct NodeReply {
    let node: Int
    let macTail: [UInt8]
    let header: UInt8
    let mask: UInt16
    let data: [UInt8]
    let error: Int
    /// The whole frame adds up too: `node` and `macTail` are outside the inner sum.
    let addressIsSure: Bool

    var isWriteAck: Bool { header & 0x80 != 0 }
    var kind: UInt8 { header & 0x7F }

    init?(_ b: [UInt8]) {
        guard b.count >= 29, b[0] == 0xB5 else { return nil }
        let p = Array(b[9..<29])
        // On hardware the sum covers the first 19 bytes plus the header byte again.
        guard (p[0..<19].checksum &+ p[0]) == p[19] else { return nil }
        node = Int(b[5])
        macTail = Array(b[6..<9])
        header = p[0]
        mask = UInt16(p[1]) << 8 | UInt16(p[2])
        data = Array(p[3..<17])
        error = Int(p[17]) << 8 | Int(p[18])
        addressIsSure = b.count == 30 && b[0..<29].checksum == b[29]
    }
}

/// What one notification carries.
enum Incoming {
    case reply(NodeReply)
    /// `B8 07 net result sum`.
    case identified(NetworkID, ok: Bool)
    /// A 164-byte IMA ADPCM block with its big-endian sequence number.
    case audio(seq: UInt16, block: ArraySlice<UInt8>)
    /// The REC_LIVE big packet's 173-byte load.
    case live(BigLive)
    /// A big-packet reply whose checksum doesn't add up: damaged on the way, so none of it is used.
    case damaged
    /// Track 1's settings slot (`A3 02 82` read on `7FCB`).
    case track(TrackSettings)
    case other

    static func parse(_ raw: [UInt8]) -> Incoming {
        var b = raw
        // During an audio stream the firmware sends big-packet replies through a text bridge:
        // `AT+GATT=<frame>\r\n`, with \r, \n and \ escaped by a backslash.
        if b.starts(with: atGatt) { b = unwrapAT(b) }
        if b.count >= 170, b[0..<4] == [0x88, 0x88, 0x88, 0x88] {
            return .audio(seq: UInt16(b[4]) << 8 | UInt16(b[5]), block: b[6..<170])
        }
        if b.count >= 184, b[0] == 0xA3, b[1] == 0x03, b[2] & 0x7F == 0x01 {
            // Byte 184 is the plain sum of bytes 0-183 (167 of 168 replies in demo1.log). The one that
            // failed had been damaged in transit; read as status, such packets gave one-second gain
            // "changes" in session 16.
            guard b.count >= 185, b[0..<184].checksum == b[184] else { return .damaged }
            return .live(BigLive(load: Array(b[11..<184])))
        }
        if b.count >= 185, b[0] == 0xA3, b[1] == 0x02, b[2] == 0x82 {
            guard b[0..<184].checksum == b[184], let t = TrackSettings(load: b) else { return .damaged }
            return .track(t)
        }
        if b.count == 7, b[0] == 0xB8 {
            return .identified(NetworkID(bytes: Array(b[2..<5])), ok: b[5] == 1)
        }
        if let r = NodeReply(b) { return .reply(r) }
        return .other
    }

    private static let atGatt = Array("AT+GATT=".utf8)

    static func unwrapAT(_ b: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var i = atGatt.count
        while i < b.count {
            let c = b[i]
            if c == 0x0D, i + 1 < b.count, b[i + 1] == 0x0A { break }
            if c == 0x5C, i + 1 < b.count {
                switch b[i + 1] {
                case 0x72: out.append(0x0D)
                case 0x6E: out.append(0x0A)
                case 0x30: out.append(0x00)
                default: out.append(b[i + 1])
                }
                i += 2
                continue
            }
            out.append(c)
            i += 1
        }
        return out
    }
}

struct Timecode: Equatable {
    var hours = 0, minutes = 0, seconds = 0, frames = 0

    /// Time of day at `date`, labelled at `rate`.
    init(timeOfDay date: Date, rate: FrameRate, calendar: Calendar = .current) {
        let c = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        hours = c.hour!; minutes = c.minute!; seconds = c.second!
        frames = min(Int(Double(c.nanosecond!) / 1e9 * Double(rate.nominal)), rate.nominal - 1)
        // Drop-frame labels don't exist at the start of most minutes.
        if rate.dropFrame, seconds == 0, minutes % 10 != 0 { frames = max(frames, rate.dropped) }
    }

    /// The timecode `count` frames after midnight at `rate`, wrapping at midnight.
    init(frameCount count: Int, rate: FrameRate) {
        let nominal = rate.nominal, d = rate.dropped
        var n = (count % rate.framesPerDay + rate.framesPerDay) % rate.framesPerDay
        if rate.dropFrame {
            // SMPTE 12M: put back the labels skipped at the start of every minute but each tenth.
            let per10 = 600 * nominal - 9 * d, perMinute = 60 * nominal - d
            let tens = n / per10, rest = n % per10
            n += 9 * d * tens + (rest > d ? d * ((rest - d) / perMinute) : 0)
        }
        frames = n % nominal
        seconds = n / nominal % 60
        minutes = n / nominal / 60 % 60
        hours = n / nominal / 3600
    }

    /// Bits from `start`: H5 M6 S6 F6 (bit `start-1` is the time-sync flag).
    init(_ bits: Bits, from start: Int) {
        hours = bits.get(start, 5)
        minutes = bits.get(start + 5, 6)
        seconds = bits.get(start + 11, 6)
        frames = bits.get(start + 17, 6)
    }

    init() {}

    var text: String { String(format: "%02d:%02d:%02d:%02d", hours, minutes, seconds, frames) }

    /// Frames since midnight at `rate`, skipping the labels drop-frame timecode skips.
    func frameCount(_ rate: FrameRate) -> Int {
        let n = (hours * 3600 + minutes * 60 + seconds) * rate.nominal + frames
        guard rate.dropFrame else { return n }
        let m = hours * 60 + minutes
        return n - rate.dropped * (m - m / 10)
    }

    /// Real seconds since midnight: frames counted at the unit's true rate (24000/1001 at 23.98).
    func seconds(_ rate: FrameRate) -> Double { Double(frameCount(rate)) / rate.fps }

    /// This timecode once `elapsed` real seconds have passed at `rate`.
    func adding(seconds elapsed: Double, rate: FrameRate) -> Timecode {
        Timecode(frameCount: frameCount(rate) + Int((elapsed * rate.fps).rounded(.down)), rate: rate)
    }
}

extension Timecode {
    /// Eight digits with or without separators; nil if that isn't a timecode at `rate`.
    init?(typed: String, rate: FrameRate) {
        let c = Array(GroupedText.characters(typed))
        let n = stride(from: 0, to: c.count, by: 2).compactMap { Int(String(c[$0..<min($0 + 2, c.count)])) }
        guard c.count == 8, n.count == 4, n[0] < 24, n[1] < 60, n[2] < 60, n[3] < rate.nominal else { return nil }
        // Drop-frame labels that don't exist.
        if rate.dropFrame, n[2] == 0, n[1] % 10 != 0, n[3] < rate.dropped { return nil }
        hours = n[0]; minutes = n[1]; seconds = n[2]; frames = n[3]
    }
}

/// What to set one unit's timecode to.
enum TimecodeTarget: Equatable {
    case timeOfDay
    /// This timecode at this moment, running on from there.
    case from(Timecode, Date)

    func timecode(at date: Date, rate: FrameRate) -> Timecode {
        switch self {
        case .timeOfDay: Timecode(timeOfDay: date, rate: rate)
        case .from(let start, let then): start.adding(seconds: date.timeIntervalSince(then), rate: rate)
        }
    }

    var text: String {
        switch self {
        case .timeOfDay: "time of day"
        case .from(let start, _): start.text
        }
    }
}

/// A unit's timecode rate, from the rate index and extended index it reports (TcLive byte 0 and
/// byte 6, GeneralLive2 byte 10 bits 1-4 and byte 11 bits 0-2). The table is read from decompiled
/// code (`FPS.java:11-30`, doc 03 section 3.3). Index 1 is 24 fps, confirmed on hardware: every
/// unit on the desk reports index 1 and its frames run 00 to 23 (the app's logs, 18 Dec 2026).
/// Other rates are code-derived and unconfirmed.
struct FrameRate: Equatable {
    let index: Int
    let extended: Int
    /// Frames per second as the label counts them (24 at 23.98).
    let nominal: Int
    /// Frames per real second.
    let fps: Double
    let dropFrame: Bool
    let name: String

    /// nil for an index outside the table (15 is a placeholder in Sidus).
    init?(index: Int, extended: Int) {
        let row: (Int, Double, Bool, String)?
        switch extended {
        case 1: row = (48, 48000 / 1001, false, "47.95")
        case 2: row = (48, 48, false, "48")
        case 3: row = (60, 60000 / 1001, true, "59.94 DF")
        default:
            switch index {
            case 0: row = (24, 24000 / 1001, false, "23.98")
            case 1: row = (24, 24, false, "24")
            case 2: row = (25, 25, false, "25")
            case 3: row = (30, 30000 / 1001, false, "29.97")
            case 4: row = (30, 30000 / 1001, true, "29.97 DF")
            case 5: row = (30, 30, false, "30")
            case 6: row = (30, 30, true, "30 DF")
            case 7: row = (50, 50, false, "50")
            case 8: row = (60, 60000 / 1001, false, "59.94")
            case 9: row = (60, 60, false, "60")
            case 10: row = (96, 96, false, "96")
            case 11: row = (100, 100, false, "100")
            case 12: row = (120, 120000 / 1001, false, "119.88")
            case 13: row = (120, 120000 / 1001, true, "119.88 DF")
            case 14: row = (120, 120, false, "120")
            default: row = nil
            }
        }
        guard let (nominal, fps, dropFrame, name) = row else { return nil }
        self.index = index; self.extended = extended
        self.nominal = nominal; self.fps = fps; self.dropFrame = dropFrame; self.name = name
    }

    /// Labels skipped at the start of each minute (but every tenth) in drop-frame.
    var dropped: Int { dropFrame ? nominal / 15 : 0 }

    /// A difference between two timecodes the short way round midnight.
    func shortest(_ seconds: Double) -> Double { seconds.remainder(dividingBy: Double(framesPerDay) / fps) }

    var framesPerDay: Int { 86_400 * nominal - dropped * (1440 - 144) }

    var text: String { "\(name) fps" }
}

enum RecordState: Int {
    case stopped, recording, paused, playing, playPaused, playStopped

    var label: String {
        switch self {
        case .stopped: "Stopped"
        case .recording: "Recording"
        case .paused: "Paused"
        case .playing: "Playing"
        case .playPaused: "Play paused"
        // The resting state after playback. Idle, like stopped.
        case .playStopped: "Stopped"
        }
    }

    var isIdle: Bool { self == .stopped || self == .playStopped }
}

/// RecLive1: the transport, counters and meters.
struct RecorderStatus: Equatable {
    var timecode = Timecode()
    /// Seconds. Counts the current take while recording.
    var elapsed = 0
    /// Seconds of recording the card has left. Only meaningful while stopped or recording.
    var remaining = 0
    /// dB below full scale; 60 is the meter's floor.
    var peakL = 60
    var peakR = 60
    var state = RecordState.stopped

    init() {}

    /// The modes in the same block are read by `RecorderModes`.
    init(recLive1 d: [UInt8]) {
        let b = Bits(d)
        self.init(counters: b)
        state = RecordState(rawValue: b.get(86, 3)) ?? .stopped
    }

    /// Timecode, elapsed, remaining and peaks: RecLive1 bits 0-79.
    private init(counters b: Bits) {
        timecode = Timecode(b, from: 1)
        elapsed = b.get(24, 10) * 3600 + b.get(34, 6) * 60 + b.get(40, 6)
        remaining = b.get(46, 10) * 3600 + b.get(56, 6) * 60 + b.get(62, 6)
        peakL = b.get(68, 6)
        peakR = b.get(74, 6)
    }

    /// The REC_LIVE big packet: RecLive1 bytes 0-2 and 3-9 with two bytes between them.
    init(big l: [UInt8]) {
        self.init(counters: Bits(Array(l[0..<3]) + Array(l[5..<12]) + Vega.zeros(4)))
        // Inferred from one recording sample: byte 13 = state << 1. See session 15.
        state = RecordState(rawValue: Int(l[13] >> 1 & 0x07)) ?? .stopped
    }
}

/// The REC_LIVE big packet, readable while the unit streams audio.
struct BigLive {
    let status: RecorderStatus
    /// Battery bars, 0-5. Inferred: byte 4's high nibble matched every unit's bars (session 15).
    let batteryBars: Int
    let gainL: Int

    init(load l: [UInt8]) {
        status = RecorderStatus(big: l)
        batteryBars = Int(l[4] >> 4)
        gainL = signMagnitude(l[19])
    }
}

/// RecLive2: recording settings.
struct RecorderSettings: Equatable {
    var sampleRate: Int
    var bitDepth: Int
    var channels: Int
    var muted: Bool
    var gainL: Int
    var monitor: Int
    var gainR: Int

    init(recLive2 d: [UInt8]) {
        sampleRate = Int(d[0] & 0x0F)
        bitDepth = Int(d[0] >> 4)
        channels = Int(d[1] >> 4)
        muted = d[4] & 0x03 != 0
        gainL = signMagnitude(d[5])
        monitor = Int(d[6])
        gainR = signMagnitude(d[7])
    }

    var sampleRateText: String { sampleRate == 5 ? "48 kHz" : "rate \(sampleRate)" }
    var bitDepthText: String { [2: "24-bit", 4: "32-bit float"][bitDepth] ?? "depth \(bitDepth)" }
    var channelsText: String { [0: "Stereo", 1: "Mono"][channels] ?? "channels \(channels)" }
}

/// GeneralLive2: name and battery.
struct UnitInfo: Equatable {
    var name: String
    /// 0-5 bars; 6 means USB powered.
    var batteryBars: Int
    var charging: Bool
    var batteryType: Int
    var fpsIndex: Int
    var fpsExtended: Int
    /// 0 Off, 1 Auto, 2 Once, 3 Free, 4-5 Rec Run (finding 66).
    var timecodeMode: Int

    init(general2 d: [UInt8]) {
        name = String(decoding: d[0..<7], as: UTF8.self).trimmingCharacters(in: .whitespaces.union(.controlCharacters))
        let v = Int(d[7]) | Int(d[8]) << 8 | Int(d[9]) << 16
        batteryBars = v >> 12 & 7
        charging = v >> 15 & 1 == 1
        batteryType = Int(d[10] >> 5)
        fpsIndex = Int(d[10] >> 1 & 0x0F)
        fpsExtended = Int((d[safe: 11] ?? 0) & 0x07)
        timecodeMode = v >> 20 & 0x0F
    }

    var frameRate: FrameRate? { FrameRate(index: fpsIndex, extended: fpsExtended) }
    var frameRateText: String { JimProduction.frameRateText(fpsIndex, fpsExtended) }

    var batteryTypeText: String { ["Deity", "Alkaline", "Lithium", "NiMH"][safe: batteryType] ?? "type \(batteryType)" }
}

/// A unit's date and time, from GeneralLive (bits 46-79: year-2000 8, month 4, day 5, hour 5,
/// minute 6, second 6). Units forget it and fall back to 2025-01-01 plus uptime (session 8).
struct DeviceClock: Equatable {
    var year, month, day, hour, minute, second: Int

    /// nil when the block carries no clock (the TC-1 reads all zeros).
    init?(general d: [UInt8]) {
        let b = Bits(d)
        year = 2000 + b.get(46, 8); month = b.get(54, 4); day = b.get(58, 5)
        hour = b.get(63, 5); minute = b.get(68, 6); second = b.get(74, 6)
        if month == 0 { return nil }
    }

    init(_ date: Date, calendar: Calendar = .current) {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        year = c.year!; month = c.month!; day = c.day!; hour = c.hour!; minute = c.minute!; second = c.second!
    }

    var encoded: [UInt8] {
        let v = (year - 2000) | month << 8 | day << 12 | hour << 17 | minute << 22 | second << 28
        var d = [UInt8](repeating: 0, count: 14)
        for bit in 0..<34 where v >> bit & 1 == 1 { d[(bit + 46) / 8] |= 1 << UInt8((bit + 46) % 8) }
        return d
    }

    func date(calendar: Calendar = .current) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))
    }

    var text: String { String(format: "%04d-%02d-%02d %02d:%02d:%02d", year, month, day, hour, minute, second) }
}

/// FileLive3: the card.
struct CardInfo: Equatable {
    /// Free space in MB, nil when the unit reports no card.
    var freeMB: Int?
    var files: Int

    init(file3 d: [UInt8]) {
        let free = Int(d[0]) | Int(d[1]) << 8 | Int(d[2]) << 16
        freeMB = free == 0xFFFFFF ? nil : free
        files = Int(d[3]) | Int(d[4]) << 8
    }
}

/// TcLive: a timecode box's (or a recorder's) timecode block.
struct TimecodeStatus: Equatable {
    var fpsIndex: Int
    var fpsExtended: Int
    var mode: Int
    var timecode: Timecode
    var userBits: [UInt8]
    var batteryBars: Int
    var charging: Bool
    /// Set by the find-me write; it doesn't clear itself (finding 67).
    var findMe: Bool

    init(tcLive d: [UInt8]) {
        fpsIndex = Int(d[0] & 0x0F)
        fpsExtended = Int(d[6] & 0x07)
        mode = Int(d[0] >> 4)
        timecode = Timecode(Bits(d[2..<5]), from: 1)
        userBits = Array(d[9..<13])
        let b = Int(d[7]) | Int(d[8]) << 8
        batteryBars = b & 7
        charging = b >> 3 & 1 == 1
        findMe = d[13] & 0x04 != 0
    }

    var frameRate: FrameRate? { FrameRate(index: fpsIndex, extended: fpsExtended) }
    var frameRateText: String { JimProduction.frameRateText(fpsIndex, fpsExtended) }

    var userBitsText: String { userBits.map { String(format: "%02X", $0) }.joined(separator: ":") }
}

/// Track 1's settings slot, from the `A3 02 82` read (finding 102): byte 3 bit 5 low cut on, bit 6
/// limiter on; byte 5 gain; byte 6 limiter threshold; byte 7 low cut in Hz.
struct TrackSettings: Equatable {
    let slot: [UInt8]

    init?(load b: [UInt8]) {
        guard b.count >= 25 else { return nil }
        slot = Array(b[11..<25])
    }

    var lowCutOn: Bool { slot[3] & 0x20 != 0 }
    var lowCutHz: Int { Int(slot[7]) }
    var limiterOn: Bool { slot[3] & 0x40 != 0 }
    var limiterThreshold: Int { signMagnitude(slot[6]) }
}

/// RecLive1's mode fields (0 Always, 1 Manual, 2 Sync Rec for record mode). Only the full RecLive1
/// read has them, not the big packet.
struct RecorderModes: Equatable {
    var colour: Int
    var recordMode: Int
    var inputMode: Int
    var outputMode: Int

    init(recLive1 d: [UInt8]) {
        let b = Bits(d)
        colour = b.get(90, 3)
        recordMode = b.get(93, 2)
        inputMode = Int(d[12] & 0x07)
        outputMode = Int(d[12] >> 4 & 0x07)
    }
}

/// GeneralLive's settings: standby and language (§3.5 of 02-pr2-recorder.md, findings 59 and 62).
struct GeneralInfo: Equatable {
    var standby: Int
    var language: Int

    init(general d: [UInt8]) {
        standby = Int(d[10] & 0x0F)
        language = Int(d[5] & 0x07)
    }
}

/// GeneralLive's version bytes 0-3 (3.5 of 02-pr2-recorder.md). The firmware byte went from 2.0 to 2.2 on the
/// PR-2s when Sidus updated them (finding 191).
struct UnitVersions: Equatable {
    var firmware: String
    var hardware: String
    var bluetooth: String

    /// nil when the block carries none.
    init?(general d: [UInt8]) {
        guard d[3] != 0 else { return nil }
        firmware = "\(d[3] >> 4).\(d[3] & 0x0F)"
        hardware = "\(d[2] >> 4).\(d[2] & 0x0F)"
        bluetooth = "\(d[0] >> 6)." + String(format: "%02d", d[0] & 0x3F)
    }
}

func frameRateText(_ index: Int, _ extended: Int) -> String {
    FrameRate(index: index, extended: extended)?.text ?? "unknown rate (\(index)/\(extended))"
}

func signMagnitude(_ b: UInt8) -> Int { b & 0x80 != 0 ? -Int(b & 0x7F) : Int(b) }

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
