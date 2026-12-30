import Foundation

/// A PR-2. Observed properties change about once a second; the audio path (`@ObservationIgnored`)
/// changes 50 times a second and is read by views on a timer.
@Observable
final class Recorder: Identifiable {
    var record: DeviceRecord
    let log: DeviceLog
    var link = LinkPhase.notSeen

    var status: RecorderStatus?
    var statusAt: Double?
    var settings: RecorderSettings?
    /// Colour, record mode, input and output: only in the full RecLive1 read.
    var modes: RecorderModes?
    /// Standby and language.
    var general: GeneralInfo?
    /// Track 1's low cut and limiter.
    var track: TrackSettings?
    /// Setting changes sent and not yet read back.
    var pendingSettings: [SettingKey: PendingSetting] = [:]
    var unit: UnitInfo?
    var versions: UnitVersions?
    var card: CardInfo?
    var batteryBars: Int?
    var gain: Int?
    /// The unit's date and time as last read, and how far it was from the Mac's at that moment.
    var clock: DeviceClock?
    var clockOffset: Double?
    /// Timecode block (rate, user bits) as last read.
    var timecodeStatus: TimecodeStatus?
    var pending: PendingRecord?
    /// Alarms the operator has not acknowledged.
    var alerts: [String] = []
    /// Warnings the operator has acknowledged, and when each was last true. One that has been gone
    /// for `acknowledgedFor` is forgotten, so it warns again if it comes back.
    var acknowledged: [String: Double] = [:]
    static let acknowledgedFor = 30.0
    /// What there is to acknowledge now, for the card's menu. Kept up by `noteHealth`.
    private(set) var clearable: [String] = []
    /// The last finished audio check or listen (checks go round the recorders in turn).
    var lastCheck: AudioCheck?
    /// Verdict and warnings last logged, so the log records changes rather than every tick.
    private(set) var lastHealth: Health?
    /// Told about anything the operator must see now (the fleet raises an alert).
    @ObservationIgnored var onUrgent: ((String) -> Void)?
    /// Status packets thrown away because their checksum failed.
    @ObservationIgnored var damagedPackets = 0

    /// The last 10 audio checks, with their sound.
    let checks: CheckArchive
    /// The unit's own meter over the last hour.
    @ObservationIgnored let signal = SignalHistory()

    /// When the status meter last read above its floor: the mic is plugged in and hearing sound.
    @ObservationIgnored var soundAt: Double?
    /// When the meter last read full scale (`Health.clipDB`).
    @ObservationIgnored var clippedAt: Double?
    /// When this recorder was last given the audio stream.
    @ObservationIgnored var audioAskedAt: Double?
    /// A check whose link never came up is not tried again before this.
    @ObservationIgnored var noCheckBefore = 0.0
    /// When its link last became ready to stream. That is seconds after the
    /// stream was asked for, and "No monitor audio" counts from here.
    @ObservationIgnored var streamingFrom: Double?
    /// This turn's first audio and loudest block.
    @ObservationIgnored private var turnAudioFrom: Double?
    @ObservationIgnored private var turnLoudest: Float = -120
    @ObservationIgnored var elapsedAdvancedAt: Double?
    @ObservationIgnored var recordingSeenAt: Double?
    @ObservationIgnored var audioAt: Double?
    @ObservationIgnored var quietSince: Double?
    @ObservationIgnored var rmsDB: Float = -120
    @ObservationIgnored var peakDB: Float = -120
    /// Lowest block RMS over the last few seconds: the noise floor.
    @ObservationIgnored var floorDB: Float = -120
    @ObservationIgnored let waveform = WaveformRing()
    @ObservationIgnored var packets = 0
    @ObservationIgnored var lostPackets = 0
    @ObservationIgnored var timecode = OffsetTracker()
    @ObservationIgnored let timecodeRoll = TimecodeRoll()
    @ObservationIgnored let elapsedRoll = ElapsedRoll()
    @ObservationIgnored private var lastSeq: UInt16?
    /// Per-second buckets over the last minute: (second, received, lost).
    @ObservationIgnored private var lossBuckets: [(second: Int, received: Int, lost: Int)] = []
    @ObservationIgnored private var floorBlocks: [Float] = []
    /// The check's sound so far, while a check (not listening) has the stream.
    @ObservationIgnored private var captured: [Float] = []
    @ObservationIgnored private var capturing = false
    /// The stream is the operator's (its page is open, or Listen), not an audio check.
    @ObservationIgnored private var capturingLive = false

    var id: String { record.mac }
    var name: String { record.name }
    /// The unit's own timecode rate: from its timecode block, else its general block.
    var frameRate: FrameRate? { timecodeStatus?.frameRate ?? unit?.frameRate }
    var timecodeOffset: Double? { timecode.offset(frameRate) }

    init(_ record: DeviceRecord, logDirectory: URL?) {
        self.record = record
        log = DeviceLog(mac: record.mac, name: record.name, directory: logDirectory)
        checks = CheckArchive(directory: logDirectory?.deletingLastPathComponent().appending(path: "Checks/\(record.mac)"))
        if let problem = checks.problem { log.alarm(problem) }
    }

    var observation: RecorderObservation {
        RecorderObservation(statusAt: statusAt, status: status ?? RecorderStatus(), elapsedAdvancedAt: elapsedAdvancedAt,
                            recordingSeenAt: recordingSeenAt,
                            audioExpected: link == .streaming, audioAskedAt: [audioAskedAt, streamingFrom].compactMap { $0 }.max(),
                            audioAt: audioAt, lastCheck: lastCheck, soundAt: soundAt, clippedAt: clippedAt,
                            quietSince: quietSince, batteryBars: batteryBars,
                            lossPercent: lossPercent, alerts: alerts, acknowledged: Set(acknowledged.keys),
                            clockWrong: clockOffset.flatMap { off in
                                // No running time in the words: each change of a warning is logged.
                                abs(off) <= 120 ? nil : abs(off) < 86400 ? "is over 2 minutes off" : clock.map { "reads \($0.text.prefix(10))" }
                            })
    }

    func health(now: Double) -> Health { Health.assess(observation, now: now) }

    var lossPercent: Double {
        let r = lossBuckets.reduce(0) { $0 + $1.received }, l = lossBuckets.reduce(0) { $0 + $1.lost }
        // A few seconds of stream for an audio check is too little to call a dropout rate:
        // 20 s of packets at least, which only listening gives.
        return r + l < 1000 ? 0 : Double(l) * 100 / Double(r + l)
    }

    // MARK: Status from the unit

    func apply(status s: RecorderStatus, at t: Double) {
        let previous = status
        if let p = previous, let pt = statusAt {
            let step = s.elapsed - p.elapsed
            // Whole seconds against our clock, with a second of slack each way for rounding and poll jitter.
            if step >= 1, Double(step) <= t - pt + 1.5 { elapsedAdvancedAt = t }
        }
        if s.state == .recording, previous?.state != .recording {
            recordingSeenAt = t
            // A dead microphone matters far more in a take than before it: say so again.
            acknowledged["No signal"] = nil
        }
        if s.state != .recording { recordingSeenAt = nil }
        status = s
        statusAt = t
        let peak = -Float(min(s.peakL, s.peakR))
        signal.add(peak, at: t)
        if peak >= Health.clipDB { clippedAt = t }
        if peak > Health.meterSoundDB { soundAt = t }
        timecode.add(s.timecode, at: t, rate: frameRate)
        timecodeRoll.add(s.timecode, at: t)
        elapsedRoll.add(s, at: t)

        guard let previous else {
            log.info("First status: \(s.state.label), timecode \(s.timecode.text), \(clockText(s.remaining)) of card left")
            return
        }
        let was = previous.state == .recording, now = s.state == .recording
        guard was != now else { return }
        if let p = pending, p.recording == now {
            log.command(now ? "Recording confirmed by the unit" : "Stop confirmed by the unit")
            pending = nil
        } else {
            raise(now ? "Started recording on the unit, not from this app" : "Stopped recording, not from this app")
        }
    }

    /// A damaged status packet: none of it is used. Logged the first time and every 20th after.
    func noteDamaged() {
        damagedPackets += 1
        if damagedPackets == 1 || damagedPackets % 20 == 0 {
            log.info("Ignored a status packet damaged in transit (\(damagedPackets) so far)")
        }
    }

    /// A read reply. Name, gain and every other setting are checked by `DeityUnit.receive`.
    func apply(_ r: NodeReply, at t: Double) {
        switch Vega.Header(rawValue: r.kind) {
        case .recLive1:
            apply(status: RecorderStatus(recLive1: r.data), at: t)
            modes = RecorderModes(recLive1: r.data)
        case .recLive2: apply(settings: RecorderSettings(recLive2: r.data))
        case .general2: apply(unit: UnitInfo(general2: r.data))
        case .file3: apply(card: CardInfo(file3: r.data))
        case .general:
            general = GeneralInfo(general: r.data)
            apply(versions: UnitVersions(general: r.data))
            if let c = DeviceClock(general: r.data) { apply(clock: c, wall: log.dateNow()) }
        case .tcLive: timecodeStatus = TimecodeStatus(tcLive: r.data)
        default: break
        }
    }

    func apply(big: BigLive, at t: Double) {
        apply(status: big.status, at: t)
        setBattery(big.batteryBars)
        gain = big.gainL
    }

    func apply(track t: TrackSettings) {
        if track == nil { log.info("Track: low cut \(t.lowCutHz) Hz, limiter \(t.limiterOn ? "on" : "off")") }
        track = t
    }

    func apply(settings s: RecorderSettings) {
        if settings == nil {
            log.info("Settings: \(s.sampleRateText), \(s.bitDepthText), \(s.channelsText), gain \(s.gainL) dB")
        }
        settings = s
        gain = s.gainL
    }

    func apply(unit u: UnitInfo) {
        if let old = unit {
            if old.frameRateText != u.frameRateText { log.alarm("Frame rate changed on the unit: \(old.frameRateText) to \(u.frameRateText)") }
        } else {
            log.info("Unit: \(u.name), battery \(u.batteryBars)/5 \(u.batteryTypeText), timecode \(u.frameRateText)")
        }
        unit = u
        setBattery(u.batteryBars)
    }

    /// `wall` is the Mac's date at receipt.
    func apply(clock c: DeviceClock, wall: Date) {
        let offset = c.date().map { $0.timeIntervalSince(wall) }
        if let offset, abs(offset) > 120, clockOffset.map({ abs($0) <= 120 }) ?? true {
            log.warning("Clock reads \(c.text), \(Int(offset / 60)) min from the Mac's")
        } else if let offset, abs(offset) <= 120, clockOffset.map({ abs($0) > 120 }) ?? false {
            log.info("Clock now reads \(c.text) (\(String(format: "%+.0f", offset)) s from the Mac)")
        }
        clock = c
        clockOffset = offset
    }

    func apply(card c: CardInfo) {
        if c.freeMB == nil, card?.freeMB != nil || card == nil { log.warning("Unit reports no card") }
        if c.freeMB != nil, card != nil, card?.freeMB == nil { log.info("Card present") }
        card = c
    }

    func setBattery(_ bars: Int) {
        if let old = batteryBars, old != bars {
            if bars <= 1, old > 1 { log.warning("Battery low: \(bars)/5") } else { log.info("Battery \(bars)/5") }
        }
        batteryBars = bars
    }

    /// An alarm that stays until the operator acknowledges it (`acknowledge`).
    func raise(_ text: String) {
        alerts.append(text)
        log.alarm(text)
        onUrgent?(text)
    }

    /// Clears the alarms, and quiets the warnings that are still true until they go and come back.
    func acknowledge(now: Double) {
        let h = health(now: now)
        guard !h.clearable.isEmpty else { return }
        log.info("Operator acknowledged: \(h.clearable.joined(separator: "; "))")
        for w in h.clearable where !alerts.contains(w) { acknowledged[Health.key(w)] = now }
        alerts = []
        clearable = []
    }

    // MARK: Audio

    func apply(audioSeq seq: UInt16, levels: BlockLevels, at t: Double) {
        if audioAt.map({ t - $0 > Health.audioStaleAfter }) ?? true {
            log.info(audioAt == nil ? "Audio stream started" : "Audio stream resumed after \(String(format: "%.1f", t - audioAt!)) s")
        }
        var lost = 0
        if let last = lastSeq {
            let gap = Int(seq &- last) - 1
            // A big jump is a restarted stream, not loss.
            if gap > 0, gap < 250 { lost = gap }
        }
        lastSeq = seq
        packets += 1
        lostPackets += lost
        waveform.appendGap(lost, at: t)
        waveform.append(low: levels.minimum, high: levels.maximum, at: t)

        let second = Int(t)
        if lossBuckets.last?.second == second {
            lossBuckets[lossBuckets.count - 1].received += 1
            lossBuckets[lossBuckets.count - 1].lost += lost
        } else {
            lossBuckets.append((second, 1, lost))
            lossBuckets.removeAll { $0.second < second - 60 }
        }

        audioAt = t
        rmsDB = levels.rmsDB
        peakDB = levels.peakDB
        if levels.peakDB >= Health.clipDB { clippedAt = t }
        if turnAudioFrom == nil {
            turnAudioFrom = t
            if link == .streaming, let asked = audioAskedAt, t - asked < 60 { log.info(String(format: "Audio started %.1f s after it was asked for", t - asked)) }
        }
        turnLoudest = max(turnLoudest, levels.rmsDB)
        floorBlocks.append(levels.rmsDB)
        if floorBlocks.count > 250 { floorBlocks.removeFirst(floorBlocks.count - 250) }
        floorDB = floorBlocks.min() ?? levels.rmsDB
        if levels.rmsDB < Health.noSignalDB {
            if quietSince == nil { quietSince = t }
        } else {
            quietSince = nil
        }

        if capturing {
            // Lost packets are silence, so the rest keeps its place in time.
            captured += [Float](repeating: 0, count: lost * MonitorDecoder.samplesPerBlock)
            captured += levels.samples
            let most = Int((capturingLive ? Self.liveMost : Self.checkMost) * MonitorDecoder.sampleRate)
            if captured.count > most { captured.removeLast(captured.count - most) }
        }
    }

    /// Longest sound kept from one check, seconds.
    private static let checkMost = 12.0
    /// And from one visit to its page, or one Listen: its first 10 minutes (19 MB as a WAV).
    static let liveMost = 600.0

    /// Given the audio stream for its turn.
    func audioTurnStarted(at t: Double, why: String, check: Bool) {
        log.info("Audio stream asked for: \(why)")
        capturing = true
        capturingLive = !check
        captured = []
        audioAskedAt = t
        turnAudioFrom = nil
        turnLoudest = -120
    }

    /// The operator opened its page during its check: the stream goes on as theirs, and is kept
    /// as one recording from where the check began.
    func checkBecameLive() { capturingLive = true }

    /// Seconds of audio this turn has brought.
    var turnAudioSeconds: Double {
        guard let from = turnAudioFrom, let last = audioAt else { return 0 }
        return max(0, last - from)
    }

    /// What this turn has heard so far: nil until there are `Health.noSignalFor` seconds of audio.
    var turnHeardSignal: Bool? {
        guard let from = turnAudioFrom, let last = audioAt, last - from >= Health.noSignalFor else { return nil }
        return turnLoudest >= Health.noSignalDB
    }

    /// The stream moves on: keep what this turn heard. A turn cut short (Listen went elsewhere,
    /// the link dropped) that got no audio says nothing; a full one that got none is a failure.
    func audioTurnEnded(at t: Double, full: Bool) {
        defer {
            turnAudioFrom = nil
            turnLoudest = -120
            capturing = false
            captured = []
        }
        let heard = turnHeardSignal
        guard heard != nil || full else { return }
        let check = AudioCheck(at: t, signal: heard ?? false, arrived: heard != nil)
        if check.signal != lastCheck?.signal || check.arrived != lastCheck?.arrived {
            if check.signal { log.info(String(format: "Audio check: signal (loudest %.0f dBFS)", turnLoudest)) }
            else if check.arrived { log.warning(String(format: "Audio check: no signal, looked twice (loudest %.0f dBFS). Is the mic plugged in?", turnLoudest)) }
            else { log.warning("Audio check: no audio arrived, tried twice") }
        }
        lastCheck = check
        guard capturing else { return }
        do {
            try checks.add(samples: captured, date: log.dateNow(), signal: check.signal, arrived: check.arrived, loudest: turnLoudest, live: capturingLive)
        } catch {
            log.warning("Couldn't save the audio: \(error.localizedDescription)")
        }
    }

    func linkDown() {
        lastSeq = nil
        audioAt = nil
        quietSince = nil
    }

    // MARK: Health log

    /// Logs verdict and warning changes. Called on the fleet's tick.
    func noteHealth(_ h: Health, at t: Double) {
        defer { lastHealth = h }
        if clearable != h.clearable { clearable = h.clearable }
        for w in h.acknowledged { acknowledged[Health.key(w)] = t }
        for (w, seen) in acknowledged where t - seen > Self.acknowledgedFor { acknowledged[w] = nil }
        guard let old = lastHealth else { return }
        if old.verdict != h.verdict, old.verdict != .waiting {
            switch h.verdict {
            case .recording: log.info("Recording verified: REC, elapsed advancing, card time left")
            case .checking: log.info("REC reported; checking elapsed advances")
            case .stalled(let why):
                log.alarm("REC not verified: \(why)")
                onUrgent?("Says REC but may not be recording: \(why)")
            case .lost(let wasRecording):
                let silence = "\(Int(Health.lostAfter(recording: wasRecording))) s"
                (wasRecording ? log.alarm : log.warning)("No status for \(silence)")
                if wasRecording { onUrgent?("Lost while recording: no status for \(silence)") }
            case .stopped: log.info("Stopped")
            case .waiting: break
            case .other(let s): log.info(s.label)
            }
        }
        let was = Self.plain(old), now = Self.plain(h)
        for w in now where !was.contains(w) { log.warning(w) }
        for w in was where !now.contains(w) { log.info("Cleared: \(w)") }
    }

    /// Warnings worth a log line: not alerts (logged when raised) and not the ones that tick every second.
    private static func plain(_ h: Health) -> [String] {
        (h.warnings + h.acknowledged).filter { !$0.hasPrefix("Status ") && !$0.hasPrefix("Monitor dropouts") && !h.alertTexts.contains($0) }
    }
}
