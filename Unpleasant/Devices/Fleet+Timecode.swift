import Foundation

/// Timecode: syncing every unit to one, setting one unit's, and how far each is from the reference.
extension Fleet {
    // MARK: Sync All

    /// Times a sync is sent before the units that missed it are reported.
    static let syncTries = 3

    /// Whether every unit can be synced to this one: it answers, so it can be linked to, and no sync is
    /// going out already.
    func canSync(through mac: String) -> Bool {
        guard let u = unit(mac), !sendingSync else { return false }
        if u.link.isLinked { return true }
        let box = timecodeBox(mac), at = recorder(mac)?.statusAt ?? box?.statusAt
        return u.link.canBeAsked && at.map { now() - $0 < (box == nil ? Health.staleAfter : TimecodeBox.staleAfter) } ?? false
    }

    /// Why a sync, or a clock change, should not go out now. `rolling` blocks it: a sync splits
    /// a rolling recorder's file (AGENTS.md). `unknown` have no fresh status, so may be rolling.
    func timecodeChecks() -> (rolling: [String], unknown: [String]) {
        let t = now()
        let rolling = recorders.filter { $0.status?.state == .recording || $0.pending?.recording == true }.map(\.name)
        let unknown = recorders.filter { r in !rolling.contains(r.name) && (r.statusAt.map { t - $0 > Health.sureFor } ?? true) }.map(\.name)
        return (rolling, unknown)
    }

    /// Sync every unit's timecode to `mac`'s.
    /// The source is what the app is linked to: it passes the command on and the rest line up to it
    /// over their own radio, as when SYNC is pressed on a TC-1 in Master Run. Four other units hold
    /// links, so first the source is made the only one (`setSolo`).
    func syncAll(to mac: String) {
        let checks = timecodeChecks()
        guard !sendingSync else { return }
        guard checks.rolling.isEmpty else { dropSync("\(checks.rolling.joined(separator: ", ")) is recording"); return }
        guard canSync(through: mac) else { dropSync("\(name(of: mac)) isn't answering"); return }
        stopSyncCheck("another sync was asked for")
        log.command("Sync All to \(name(of: mac)): connecting")
        outcome = nil
        syncRun = SyncRun(mac: mac, accepted: Set(checks.unknown), stage: .connecting(until: now() + 30, alone: false))
        transport?.setSolo(mac)
    }

    func soloReady(_ mac: String) {
        guard let run = syncRun, run.mac == mac, case .connecting(let until, _) = run.stage else { return }
        syncRun?.stage = .connecting(until: until, alone: true)
    }

    /// Moves a sync on. Called on every tick.
    func advanceSync() {
        guard let run = syncRun else { return }
        switch run.stage {
        case .connecting(let until, let alone):
            // Seconds have passed since the operator confirmed, so it is all checked again: anything
            // wrong and nothing is sent. The engine checks once more as the frames go out.
            let checks = timecodeChecks()
            let missing = checks.unknown.filter { !run.accepted.contains($0) }
            if !checks.rolling.isEmpty {
                dropSync("\(checks.rolling.joined(separator: ", ")) started recording")
            } else if alone, missing.isEmpty {
                sendSync(run)
            } else if now() >= until {
                dropSync(alone ? "no fresh status from \(missing.joined(separator: ", "))" : "couldn't connect to \(name(of: run.mac)) in 30 s")
            }
        case .sending(let until):
            guard now() >= until else { return }
            // Every unit has taken it, or never will. The mesh comes back and the readings start afresh.
            for r in recorders { r.timecode.reset() }
            for b in timecodes { b.timecode.reset() }
            transport?.setSolo(nil)
            // Read once a minute otherwise. Long enough for the mesh to be back; after that each reading
            // asks for more until the box is measured.
            transport?.readBoxes(for: 45)
            syncRun?.stage = .checking(until: now() + 54)
            outcome = Outcome(text: "Sync All to \(name(of: run.mac)) sent", ok: true, at: now())
        case .checking(let until):
            if run.waiting.isEmpty, !run.silent.isEmpty, run.tries < Self.syncTries {
                // Judged by what those units read since, never by what the sync assumed.
                let read = run.silent.allSatisfy { mac in (recorder(mac)?.timecode.readings ?? timecodeBox(mac)?.timecode.readings ?? 0) >= 2 }
                if read || now() >= until - 34 { syncAgain(run) }
                return
            }
            if now() >= until || syncMeasured == units.count { verifySync(run) }
        }
    }

    private func sendSync(_ run: SyncRun) {
        guard let source = unit(run.mac), let from = target(source), let tc1 else { return }
        let others = units.filter { $0.id != run.mac }.compactMap(target)
        let userBits = timecodeBox(run.mac)?.status?.userBits ?? recorder(run.mac)?.timecodeStatus?.userBits
            ?? timecodes.compactMap(\.status?.userBits).first ?? [0, 0, 0, 0]
        let what = "Sync All to \(source.name)"
        log.command(what)
        // Every unit takes the source's user bits: expected, not an uncommanded change.
        let bits = userBits.map { String(format: "%02X", $0) }.joined(separator: ":")
        for d in units {
            d.log.command("\(what): sent")
            if d.reading(.userBits).map({ $0 != bits }) ?? false { d.pendingSettings[.userBits] = PendingSetting(want: bits, quietUntil: now() + 40) }
        }
        syncRun?.stage = .sending(until: now() + TC1Service.syncTakes)
        syncRun?.waiting = Set(others.map(\.mac))
        // Every unit takes the source's timecode: shown at once, then read back and verified.
        let t = now()
        if let b = best(run.mac), let shown = roll(run.mac)?.timecode(now: t, rate: b.rate) {
            for d in units { assume(d.id, offset: b.offset, shown, until: t + TC1Service.syncTakes) }
        }
        tc1.sync(to: from, units: others, userBits: userBits) { [weak self] mac, result in self?.syncAnswered(run.mac, mac, result) }
    }

    private func syncAnswered(_ source: String, _ mac: String, _ result: CommandResult) {
        guard let run = syncRun, run.mac == source, run.waiting.contains(mac) else { return }
        syncRun?.waiting.remove(mac)
        switch result {
        case .confirmed, .replaced: break
        case .notSent(let why):
            // For every unit alike: the source passes one command on.
            dropSync(why)
        case .refused(let error):
            unit(mac)?.log.warning("Refused the sync: error \(error)")
            syncRun?.silent.insert(mac)
        case .unconfirmed:
            unit(mac)?.log.info("Didn't acknowledge the sync")
            syncRun?.silent.insert(mac)
        }
    }

    /// Some units didn't acknowledge the sync. Their timecode may show they took it all the same; if it
    /// doesn't, it is sent again, to every unit, by the same steps and with the same checks.
    private func syncAgain(_ run: SyncRun) {
        let off = run.silent.filter { mac in
            guard recorder(mac)?.timecode.readings ?? timecodeBox(mac)?.timecode.readings ?? 0 >= 2, let ref = best(run.mac), let own = best(mac) else { return true }
            return !SyncReading(seconds: ref.rate.shortest(own.offset - ref.offset), rate: ref.rate, tolerance: OffsetTracker.stray).withinTolerance
        }
        guard !off.isEmpty else { syncRun?.silent = []; return }
        let names = off.map(name(of:)).sorted().joined(separator: ", ")
        guard timecodeChecks().rolling.isEmpty else {
            log.warning("\(names) didn't acknowledge the sync. Not sent again: a microphone is recording")
            syncRun?.silent = []
            return
        }
        log.command("\(names) didn't acknowledge the sync: sending it again")
        outcome = nil
        syncRun = SyncRun(mac: run.mac, accepted: run.accepted, stage: .connecting(until: now() + 30, alone: false), tries: run.tries + 1)
        transport?.setSolo(run.mac)
    }

    private func stopSyncCheck(_ why: String) {
        guard let run = syncRun, case .checking = run.stage else { return }
        syncRun = nil
        log.warning("Sync All to \(name(of: run.mac)) not verified: \(why) while it was being checked")
    }

    private func dropSync(_ why: String) {
        // It was already shown as done: the units' own readings again.
        if case .sending = syncRun?.stage { for d in units { settleTimecode(d.id, worked: false) } }
        syncRun = nil
        transport?.setSolo(nil)
        log.alarm("Sync not sent: \(why)")
        outcome = Outcome(text: "Sync not sent: \(why)", ok: false, at: now())
    }

    private func verifySync(_ run: SyncRun) {
        syncRun = nil
        let source = recorder(run.mac).map { ($0.timecodeOffset, $0.frameRate) } ?? timecodeBox(run.mac).map { ($0.timecodeOffset, $0.frameRate) }
        guard let (sourceOffset, sourceRate) = source, let sourceOffset, let sourceRate else {
            log.warning("Sync not verified: no fresh timecode from \(name(of: run.mac))")
            outcome = Outcome(text: "Sync sent but not verified: no fresh timecode from \(name(of: run.mac))", ok: false, at: now())
            return
        }
        var off: [String] = []
        func judge(_ name: String, _ offset: Double?, _ rate: FrameRate?, _ log: DeviceLog) {
            guard let o = offset else {
                log.warning("Sync not verified: not enough fresh timecode readings, or frame rate not read")
                off.append("\(name) (no readings)")
                return
            }
            if let rate, rate != sourceRate {
                log.alarm("Sync: this unit runs at \(rate.text), the source at \(sourceRate.text)")
            }
            let f = (o - sourceOffset) * sourceRate.fps
            let tolerance = syncTolerance * sourceRate.fps
            if abs(f) <= tolerance {
                log.info(String(format: "Sync verified: %+.1f frames from the source (live tolerance ±%.0f)", f, tolerance))
            } else {
                log.alarm(String(format: "Sync failed: %+.1f frames from the source", f))
                off.append(name)
            }
        }
        for r in recorders where r.id != run.mac { judge(r.name, r.timecodeOffset, r.frameRate, r.log) }
        for b in timecodes where b.id != run.mac { judge(b.name, b.timecodeOffset, b.frameRate, b.log) }
        if off.isEmpty {
            log.info("Sync verified on every unit")
            outcome = Outcome(text: "Every unit is in sync with \(name(of: run.mac))", ok: true, at: now())
        } else {
            log.alarm("Sync not verified on \(off.joined(separator: ", "))")
            outcome = Outcome(text: "Sync not verified on \(off.joined(separator: ", "))", ok: false, at: now())
        }
    }

    /// Units whose timecode has been measured since the sync.
    private var syncMeasured: Int {
        recorders.filter { $0.timecodeOffset != nil }.count + timecodes.filter { $0.timecodeOffset != nil }.count
    }

    /// What a sync or timecode set is doing now, for the foot of the window; nil when none is.
    func timecodeProgress() -> String? {
        switch syncRun?.stage {
        case .connecting: return "Sync All to \(name(of: syncRun!.mac)): connecting"
        case .sending: return "Sync All to \(name(of: syncRun!.mac)): sending"
        case .checking, nil: break
        }
        if timecodeSets.isEmpty { return nil }
        return timecodeSets.map { "Setting \(name(of: $0.key)) to \($0.value.text)" }.sorted().joined(separator: ", ")
    }

    // MARK: One unit's timecode

    /// Not while the unit may be rolling (a timecode change is no safer than a sync, which splits
    /// the file) or a sync is running.
    func canSetTimecode(_ mac: String) -> Bool {
        guard let u = unit(mac), u.record.node != nil, !sendingSync, timecodeSets[mac] == nil,
              u.link.canBeAsked else { return false }
        if let r = u as? Recorder {
            return r.frameRate != nil && r.status?.state == .stopped && r.pending == nil
                && r.statusAt.map { now() - $0 < Health.staleAfter } ?? false
        }
        return timecodeBox(mac)?.frameRate != nil
    }

    /// Sets this unit's timecode, and no other's.
    func setTimecode(_ mac: String, to target: TimecodeTarget) {
        guard canSetTimecode(mac), let u = unit(mac), let to = self.target(u), let service = service(mac),
              let rate = recorder(mac)?.frameRate ?? timecodeBox(mac)?.frameRate else { return }
        outcome = nil
        // It would no longer match a sync still being checked.
        stopSyncCheck("\(u.name)'s timecode was set")
        u.log.command("Setting timecode to \(target.text)")
        timecodeSets[mac] = target
        // Shown at once; held until it is read back or given up on.
        let t = now(), new = target.timecode(at: Date(), rate: rate)
        assume(mac, offset: new.seconds(rate) - t, new, until: t + 12)
        service.setTimecode(target, rate: rate, on: to) { [weak self] mac, result in self?.timecodeAnswered(mac, target, result) }
        // Its timecode is measured again once the new one is read.
        if timecodeBox(mac) != nil { transport?.readBoxes(for: 15) }
    }

    private func timecodeAnswered(_ mac: String, _ target: TimecodeTarget, _ result: CommandResult) {
        guard timecodeSets[mac] == target, let u = unit(mac) else { return }
        timecodeSets[mac] = nil
        settleTimecode(mac, worked: result == .confirmed)
        let why: String
        switch result {
        case .confirmed:
            u.log.command("Timecode confirmed by the unit")
            outcome = Outcome(text: "\(u.name)'s timecode is set to \(target.text)", ok: true, at: now())
            return
        case .refused(let error): why = "the unit refused, error \(error)"
        case .notSent(let reason): why = reason
        case .unconfirmed: why = "the unit didn't read it back"
        case .replaced: return
        }
        u.log.alarm("Timecode not set to \(target.text): \(why)")
        outcome = Outcome(text: "\(u.name)'s timecode was not set to \(target.text): \(why)", ok: false, at: now())
    }

    private func roll(_ mac: String) -> TimecodeRoll? { recorder(mac)?.timecodeRoll ?? timecodeBox(mac)?.timecodeRoll }

    private func assume(_ mac: String, offset: Double, _ timecode: Timecode, until: Double) {
        recorder(mac)?.timecode.assume(offset, until: until)
        timecodeBox(mac)?.timecode.assume(offset, until: until)
        roll(mac)?.assume(timecode, at: now(), until: until)
    }

    /// From here its readings are shown: with what was assumed if it was read back, else alone.
    private func settleTimecode(_ mac: String, worked: Bool) {
        if worked {
            recorder(mac)?.timecode.settle()
            timecodeBox(mac)?.timecode.settle()
        } else {
            recorder(mac)?.timecode.forget()
            timecodeBox(mac)?.timecode.forget()
        }
        roll(mac)?.settle()
    }

    // MARK: Compared with the reference

    /// A unit's timecode offset as best known (`OffsetTracker.best`), while its readings are fresh.
    private func best(_ mac: String) -> (offset: Double, sure: Bool, rate: FrameRate)? {
        let r = recorder(mac), b = timecodeBox(mac)
        guard let rate = r?.frameRate ?? b?.frameRate, let own = r?.timecode.best(rate) ?? b?.timecode.best(rate),
              let at = r?.statusAt ?? b?.statusAt, now() - at < (b == nil ? Health.staleAfter : TimecodeBox.staleAfter) else { return nil }
        return (own.offset, own.sure, rate)
    }

    /// Ahead (+) or behind (-) the timecode reference, in its frames; nil with no reference chosen,
    /// or without a fresh reading and a known frame rate on both.
    func sync(_ mac: String) -> SyncReading? {
        guard let reference = library.timecodeReference, let ref = best(reference), let own = best(mac) else { return nil }
        return SyncReading(seconds: ref.rate.shortest(own.offset - ref.offset), rate: ref.rate,
                           tolerance: ref.sure && own.sure ? syncTolerance : OffsetTracker.stray)
    }
}
