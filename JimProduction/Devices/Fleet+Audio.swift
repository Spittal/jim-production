import Foundation

/// The audio stream: which recorder has it, for a check, a page or listening.
extension Fleet {
    // MARK: Audio checks

    /// Longest one look lasts: about 1.5 s for the stream to start, then `checkLength` of audio.
    static let audioTurn = 10.0
    /// Seconds of audio a check listens to and keeps.
    static let checkLength = 6.0
    /// Checks go round the microphones one by one (owner, 29 Dec 2026), one starting every this
    /// many seconds: 14 microphones in about 14 minutes.
    static let checkEvery = 60.0
    /// A check that heard nothing is repeated this soon, ahead of its turn.
    static let recheckFailed = 300.0
    /// No stream for at least this long after one ends: its unit's link is let go 10 s after.
    static let checkRest = 12.0
    /// The first check waits this long after the first status, while links settle.
    static let firstCheckAfter = 15.0
    /// Seconds allowed for the link a check needs to come up before the turn's
    /// clock starts anyway.
    static let linkWait = 12.0
    /// Diagnostics: `--audio-pin NAME` keeps the stream on one recorder.
    static let audioPin = CommandLine.arguments.firstIndex(of: "--audio-pin").map { CommandLine.arguments[$0 + 1] }

    /// Status alone answers "is it recording" and, through the unit's own meter, "is sound coming
    /// in"; only the stream tells a quiet room from an unplugged mic. So the stream goes round the
    /// recorders, one short check at a time with a long rest between (each check makes a link and
    /// starts and stops a stream, and hangs have followed those: findings 162, 169). It stays on
    /// one recorder while the operator has its page open or listens to it; checks wait meanwhile.
    ///
    /// Next in the round: a failed check due again, else whoever was checked longest ago. A unit
    /// that isn't answering is left alone: it would only be linked to over and over.
    private func nextCheck(among ready: [Recorder], at t: Double) -> String? {
        let due = ready.filter { r in t >= r.noCheckBefore && r.statusAt.map { t - $0 < Health.staleAfter } ?? false }
        let failed = due.filter { r in r.lastCheck.map { !$0.signal } ?? false && r.audioAskedAt.map { t - $0 >= Self.recheckFailed } ?? false }
        return (failed.isEmpty ? due : failed).min { ($0.audioAskedAt ?? -.infinity) < ($1.audioAskedAt ?? -.infinity) }?.id
    }

    /// What a recorder's stream is for now, nil if it hasn't got it.
    enum StreamUse { case check, listening, page }
    func streamUse(_ r: Recorder) -> StreamUse? {
        guard audioMac == r.id else { return nil }
        return !audioPinned ? .check : listening == r.id ? .listening : .page
    }

    /// The operator opened this microphone's page: its stream runs while the page is open, without
    /// sound until Listen. Listening to another one stops.
    func openPage(_ mac: String) {
        if let l = listening, l != mac { listen(to: nil) }
        viewing = mac
    }

    func closePage(_ mac: String) {
        if listening == mac { listen(to: nil) }
        if viewing == mac { viewing = nil }
    }

    func rotateAudio(at t: Double) {
        guard transport != nil else { return }
        // A sync wants no stream anywhere, and no link but its source's.
        // Already while the sync is being confirmed: the link is wanted, and a stream takes 10 s to let go.
        if syncing || { if case .syncTo = confirming { true } else { false } }() {
            if let old = audioMac {
                recorder(old)?.audioTurnEnded(at: t, full: false)
                audioMac = nil
                audioPinned = false
                transport?.setAudio(nil)
            }
            return
        }
        // A relayed recorder can be checked too: it is linked to for the stream, and stays in the
        // running while that link comes up.
        let ready = recorders.filter { r in
            guard r.record.node != nil else { return false }
            switch r.link {
            case .polling, .streaming, .commanding, .relayed: return true
            default: return r.id == audioMac
            }
        }
        let current = audioMac.flatMap { mac in ready.first { $0.id == mac } }
        let pinned = Self.audioPin.flatMap { pin in ready.first { $0.name == pin }?.id }
            ?? listening.flatMap { l in ready.contains { $0.id == l } ? l : nil }
            ?? viewing.flatMap { v in ready.first { $0.id == v && $0.statusAt.map { t - $0 < Health.lostAfter(recording: false) } ?? false }?.id }
        // The other recorders have stopped answering while this one streams.
        let others = ready.filter { $0.id != audioMac }
        let silent = others.filter { $0.statusAt.map { t - $0 > Health.sureFor } ?? true }.count
        let starved = audioMac != nil && others.count >= 4 && silent * 2 >= others.count && t - audioTurnFrom > 2

        var next: String?
        var full = false
        if let pinned {
            next = pinned
            if starved, t - audioStarvedNoteAt > 30, let r = recorder(pinned) {
                audioStarvedNoteAt = t
                log.warning("Listening to \(r.name) is holding up status from \(silent) other microphones. Stop listening if it goes on.")
            }
        } else if let current {
            // The turn is timed from when its link is ready, within `linkWait` of asking.
            if audioLinkedAt == nil, current.link == .streaming { audioLinkedAt = t }
            let ran = audioLinkedAt.map { t - $0 } ?? max(0, t - audioTurnFrom - Self.linkWait)
            if audioPinned {
                // The operator closed the page or stopped listening: stream off now.
                full = false
            } else if audioLinkedAt == nil, t - audioTurnFrom >= Self.linkWait {
                // The link for this check never came up. That says nothing about
                // the mic's audio, so no result and no warning; it is tried again in a minute.
                current.log.info("Audio check not done: no link to it after \(Int(Self.linkWait)) s. Trying again in a minute.")
                current.noCheckBefore = t + 60
                current.audioAskedAt = nil
            } else if starved {
                current.log.warning("Audio check stopped: status from \(silent) other microphones had stopped. Recording status comes first; trying again later.")
                audioRestUntil = t + 30
            } else if current.turnHeardSignal == true, current.turnAudioSeconds >= Self.checkLength || ran >= Self.audioTurn {
                full = true
            } else if ran < Self.audioTurn {
                return
            } else if !audioRechecking {
                // Nothing heard, or no audio: look once more before it counts.
                audioRechecking = true
                audioTurnFrom = t
                audioLinkedAt = current.link == .streaming ? t : nil
                return
            } else {
                full = true
            }
            audioRestUntil = max(audioRestUntil, audioCheckFrom + Self.checkEvery, t + Self.checkRest)
        } else if audioMac == nil {
            if audioRestUntil == 0 { audioRestUntil = t + Self.firstCheckAfter }
            if t >= audioRestUntil { next = nextCheck(among: ready, at: t) }
        }
        if let pinned, pinned == audioMac, !audioPinned {
            // The operator opened this one during its check: the stream is theirs now.
            audioPinned = true
            recorder(pinned)?.checkBecameLive()
        }
        guard next != audioMac else { return }
        if let old = audioMac { recorder(old)?.audioTurnEnded(at: t, full: full) }
        audioMac = next
        audioPinned = next != nil && next == pinned
        audioTurnFrom = t
        audioCheckFrom = t
        audioLinkedAt = nil
        audioRechecking = false
        if let next, let r = recorder(next) {
            let why = !audioPinned ? "audio check, its turn" : listening == next ? "listening" : "its page is open"
            r.audioTurnStarted(at: t, why: why, check: !audioPinned)
        }
        transport?.setAudio(next)
    }

    /// The app is quitting with a microphone's page open: keep what its stream brought.
    func keepLiveAudio() {
        guard audioPinned, let mac = audioMac else { return }
        recorder(mac)?.audioTurnEnded(at: now(), full: false)
    }

    func listen(to mac: String?) {
        if let old = listening { recorder(old)?.log.info("Stopped listening") }
        listener.stop()
        listening = nil
        guard let mac, let r = recorder(mac) else { return }
        do {
            try listener.start()
            listening = mac
            r.log.info("Listening")
        } catch {
            r.log.warning("Can't play audio: \(error.localizedDescription)")
        }
    }
}
