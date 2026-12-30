import Foundation

/// One unit's own link: setting it up, sending steps in order, reading its status while it rests,
/// its audio stream, and clearing it when it stops answering.
///
/// What held up on hardware (sessions 8-15), and must stay so:
/// - identify, then the full reads, then audio;
/// - while streaming, a REC_LIVE big-packet read every second, and nothing on FF02;
/// - audio-on and audio-off are not trusted: each is sent again until the packets start or stop;
/// - commands pause the stream.
final class UnitLink {
    enum Step {
        case write(Vega.Packet, gap: Double)
        /// Made at the moment it is sent, for frames that carry the time.
        case writeNow(() -> Vega.Packet, gap: Double)
        case audio(wanted: Bool)
        case phase(LinkPhase)
        /// Everything before this has gone out.
        case mark(() -> Void)
    }

    /// Seconds between status reads. One a second since 29 Dec 2026 (owner: a hang costs far more than
    /// a slower read, and our traffic is the suspect).
    static let pollEvery = 1.0
    /// Seconds between reads of name and battery.
    static let slowEvery = 10.0
    /// Read once a second, with some reads lost, a unit heard this recently is answering.
    static let answering = 4.0
    /// Silent this long: its audio is switched on and off to clear it.
    static let silentAfter = 10.0
    static let nudgesAllowed = 6
    /// Connected, but its services not found or not subscribed to in this long: start again.
    static let setUpWithin = 15.0
    /// Seconds before audio-on is sent again when no audio has arrived.
    static let audioRetry = 3.0
    /// A unit in audio mode takes no FF02 writes in, and writes it doesn't take in make the Mac refuse
    /// writes to the other links (finding 139). So the last read sent to a unit gets this long to be
    /// answered before audio-on follows.
    static let audioHold = 0.4

    var record: DeviceRecord
    /// The unit has shown its node id since launch, so the saved one is right.
    var nodeIsKnown = false
    var mac: String { record.mac }
    private unowned let wire: Wire
    /// Told of every change of phase, with a line for the unit's log if there is one.
    private let changed: (UnitLink, LinkPhase, String?) -> Void
    /// Told when `nudgesAllowed` tries didn't bring it back.
    var onGivenUp: (() -> Void)?

    private(set) var phase = LinkPhase.connecting(attempt: 1)
    private(set) var attempt = 1
    /// When it last started connecting.
    private(set) var since: Double
    /// One of the entry units, which keep their link. The rest are linked while they are needed.
    var entry = false
    private(set) var steps: [Step] = []
    private var nextAt = 0.0

    private var writable = false
    private var hearsStatus = false
    private var hearsBig = false
    private var identifySent: [Double] = []

    private var lastPoll = -Double.infinity
    private var lastSlow = -Double.infinity
    /// When its status last arrived on this link, or it connected.
    private(set) var heardAt: Double?
    private var nudgedAt = -Double.infinity
    private(set) var nudges = 0

    /// This is the recorder whose stream is wanted.
    private(set) var streams = false
    private var audioWanted = false
    private var audioOnAt: Double?
    private var audioRetries = 0
    private var audioHoldUntil = 0.0
    private(set) var audioAt: Double?
    private(set) var audioOffAt = -Double.infinity
    /// Told to stop its audio and not yet seen to have stopped: sent nothing but audio-off.
    private(set) var stopping = false

    init(_ record: DeviceRecord, wire: Wire, streams: Bool, at t: Double, changed: @escaping (UnitLink, LinkPhase, String?) -> Void) {
        self.record = record
        self.wire = wire
        self.changed = changed
        self.streams = streams && record.kind == .recorder
        since = t
    }

    var isRecorder: Bool { record.kind == .recorder }
    /// Set up, with nothing waiting to go out: takes a command now.
    var isResting: Bool { (phase == .polling || phase == .streaming) && steps.isEmpty }
    /// Can pass frames on to other units: one that streams ignores them (session 15).
    var canRelay: Bool { isResting && phase == .polling && !stopping && nudges == 0 }
    func isAnswering(at t: Double) -> Bool { heardAt.map { t - $0 < Self.answering } ?? false }
    var isBeingCleared: Bool { nudges > 0 && nudges < Self.nudgesAllowed }

    /// Something isn't finished, so the link mustn't be let go: a stream, one still stopping, steps to
    /// send, or status not yet heard again since a stream (let go like that the unit would sit in audio
    /// mode answering nobody, finding 144). `LinkPlan.afterStream` comes on top.
    func isUnfinished(at t: Double) -> Bool {
        streams || stopping || !steps.isEmpty || isBeingCleared || (audioAt.map { t - $0 < 1 } ?? false)
            || (phase == .polling && (heardAt ?? -.infinity) <= audioOffAt) || t - audioOffAt < LinkPlan.afterStream
    }

    func set(_ p: LinkPhase, _ note: String? = nil) {
        phase = p
        changed(self, p, note)
    }

    // MARK: Coming up and going down

    func connected(at t: Double) {
        writable = false
        hearsStatus = false
        hearsBig = false
        steps = []
        identifySent = []
        audioAt = nil
        stopping = false
        heardAt = t
        nudges = 0
        set(.discovering, attempt > 1 ? "Reconnected" : "Linked")
    }

    func lost(_ why: String, at t: Double) {
        attempt += 1
        since = t
        // Nothing left of what was to be sent: the commands waiting on it find another way.
        steps = []
        set(.connecting(attempt: attempt), why)
    }

    func canWrite() { writable = true }
    func hears(big: Bool) { if big { hearsBig = true } else { hearsStatus = true } }

    /// The unit's answer to the network check. Result 1 accepts; 0 refuses (finding 84: the unit had
    /// left the network, finding 128).
    func identified(ok: Bool, net: NetworkID) {
        guard isRecorder else { set(.polling, "On the network"); return }
        set(.reading, "On the network. Reading settings")
        guard let node = record.node else { return }
        // Its id may have changed while the app was closed, and then it would answer nothing asked of the
        // old one. Asked by every id, it answers with its own, and the rest go to that.
        steps = nodeIsKnown ? [] : [.write(.live(Vega.read(.general2, net: net, nodes: Vega.allNodes)), gap: 0.6)]
        steps += PR2Service.everything.map { read in
            .writeNow({ [weak self] in read.packet(net: net, nodes: [self?.record.node ?? node]) }, gap: read == .track ? 0.3 : 0.25)
        }
        steps += [.phase(streams ? .streaming : .polling), .audio(wanted: streams)]
    }

    var isIdentifying: Bool { phase == .identifying }

    func heard(at t: Double) { heardAt = t }
    func heardAudio(at t: Double) { audioAt = t }

    // MARK: Sending

    /// Frames passed on for other units: this unit's own state doesn't change.
    func relay(_ s: [Step]) { steps += s }

    /// Pauses audio, runs `s`, then goes back to rest. Hardware only took commands reliably with audio off.
    func command(_ s: [Step]) {
        // Only what is urgent comes here while the first reads are still going out: it goes ahead of them.
        if phase == .reading { steps = [.phase(.commanding)] + s + [.phase(.reading)] + steps; return }
        steps += [.phase(.commanding), .audio(wanted: false)]
        if streams { steps += [.write(.big(Vega.audio(false)), gap: 0.3), .write(.big(Vega.audio(false)), gap: 0.4)] }
        steps += s + [.phase(streams ? .streaming : .polling), .audio(wanted: streams)]
    }

    /// Gives this recorder the stream, or takes it away.
    func setStreams(_ on: Bool, at t: Double) {
        guard isRecorder, on != streams else { return }
        streams = on
        // A link still setting up, or sending a command, takes this up when it rests.
        if isResting { takeUpStream(at: t) }
    }

    private func takeUpStream(at t: Double) {
        if streams, phase == .polling {
            audioWanted = true
            // Reads already sent to it are answered first.
            audioHoldUntil = t + Self.audioHold
            audioOnAt = nil
            audioRetries = 0
            set(.streaming)
        } else if !streams, phase == .streaming {
            audioWanted = false
            // Audio-off, then nothing else until its audio has stopped.
            stopping = true
            audioOffAt = t
            steps.append(.write(.big(Vega.audio(false)), gap: 0.1))
            set(.polling)
        }
    }

    /// Quitting: the stream goes off now.
    func stopForGood(at t: Double) {
        guard isRecorder, phase.isLinked, phase == .streaming || stopping || streams else { return }
        wire.write(.big(Vega.audio(false)), to: mac)
        audioOffAt = t
    }

    // MARK: Every tick

    /// `quiet`: links are about to be let go, so nothing new is asked. `mayClear`: no reason elsewhere
    /// for this unit's silence, and no other unit being cleared.
    func tick(at t: Double, net: NetworkID, quiet: Bool, mayClear: () -> Bool) {
        guard phase.isLinked else { return }
        while case .mark(let tell) = steps.first {
            steps.removeFirst()
            tell()
        }
        if let step = steps.first {
            guard t >= nextAt else { return }
            switch step {
            case .write(let p, let gap):
                guard wire.ready(mac, for: p) else { return }
                wire.write(p, to: mac)
                nextAt = t + gap
            case .writeNow(let make, let gap):
                let p = make()
                guard wire.ready(mac, for: p) else { return }
                wire.write(p, to: mac)
                nextAt = t + gap
            case .audio(let on):
                audioWanted = on
                audioOnAt = nil
                audioRetries = 0
            case .phase(let p): set(p)
            case .mark: break
            }
            steps.removeFirst()
            return
        }
        guard !quiet else { return }
        // The stream can be asked for or dropped while the link is setting up or sending a command.
        if isRecorder, !stopping, nudges == 0, streams != (phase == .streaming), isResting {
            takeUpStream(at: t)
            return
        }
        switch phase {
        case .discovering:
            if writable, hearsStatus, !isRecorder || hearsBig {
                set(.identifying, "Checking it is on network \(net)")
            } else if let heardAt, t - heardAt > Self.setUpWithin {
                set(.failed("Didn't finish linking"), "Linked, but not ready to use after \(Int(Self.setUpWithin)) s; reconnecting")
                wire.disconnect(mac)
            }
        case .identifying: identify(net, at: t)
        case .streaming: stream(at: t)
        case .polling: rest(net, at: t, mayClear: mayClear)
        default: break
        }
    }

    private func identify(_ net: NetworkID, at t: Double) {
        if let last = identifySent.last, t - last < 1 { return }
        guard identifySent.count < 5 else {
            set(.failed("No answer to the network check"), "No answer to the network check after 5 tries; reconnecting")
            wire.disconnect(mac)
            return
        }
        let p = Vega.Packet.live(Vega.identify(net))
        guard wire.ready(mac, for: p) else { return }
        identifySent.append(t)
        wire.write(p, to: mac)
    }

    private func stream(at t: Double) {
        // No status read for the first 3 s unless the audio is already flowing: a stream starting is
        // when the Mac refuses writes (finding 139), and a read then adds to it. After that, once a
        // second whatever happens: a unit whose audio never starts must not be shown as lost.
        let flowing = audioAt.map { t - $0 < 1 } ?? false
        let settled = audioOnAt.map { t - $0 > 3 } ?? false
        let read = Vega.Packet.big(Vega.bigLiveRead)
        if flowing || settled || !audioWanted, t - lastPoll >= 1, wire.ready(mac, for: read) {
            lastPoll = t
            wire.write(read, to: mac)
        }
        guard audioWanted, t >= audioHoldUntil else { return }
        let silent = audioAt.map { t - $0 > 1.5 } ?? true
        let waited = audioOnAt.map { t - $0 > Self.audioRetry } ?? true
        let on = Vega.Packet.big(Vega.audio(true))
        if silent, waited, wire.ready(mac, for: on) {
            if audioOnAt != nil {
                audioRetries += 1
                // The first repeats are routine: the write carries no acknowledgement.
                if audioRetries == 4 || audioRetries % 20 == 0 { set(.streaming, "Audio didn't start; asking again (\(audioRetries))") }
            }
            audioOnAt = t
            wire.write(on, to: mac)
        } else if !silent {
            audioRetries = 0
        }
    }

    private func rest(_ net: NetworkID, at t: Double, mayClear: () -> Bool) {
        guard let node = record.node else { return }
        // Audio-off is not trusted either. A unit still sending audio is in audio mode: it is sent
        // audio-off again every second and no reads, until half a second passes with no audio.
        if isRecorder, nudges % 2 == 0 {
            let still = audioAt.map { t - $0 < 0.5 } ?? false
            if still { stopping = true }
            if stopping {
                if !still, t - audioOffAt >= 0.6 {
                    stopping = false
                } else {
                    let off = Vega.Packet.big(Vega.audio(false))
                    if still, t - audioOffAt >= 1, wire.ready(mac, for: off) {
                        audioOffAt = t
                        wire.write(off, to: mac)
                    }
                    return
                }
            }
        }
        clear(at: t, mayClear: mayClear)
        if nudges % 2 == 1 { return }
        let live: Vega.Header = isRecorder ? .recLive1 : .tcLive
        let slow = t - lastSlow >= Self.slowEvery
        let read = Vega.Packet.live(Vega.read(slow ? .general2 : live, net: net, nodes: [node]))
        guard t - lastPoll >= Self.pollEvery, wire.ready(mac, for: read) else { return }
        lastPoll = t
        if slow { lastSlow = t }
        wire.write(read, to: mac)
    }

    /// A linked recorder that answers no reads: MIC 1 stopped answering after an audio turn and stayed
    /// that way across reconnects, as if still in audio mode with no audio coming (finding 144). Audio
    /// on, then off 2 s later, and again.
    private func clear(at t: Double, mayClear: () -> Bool) {
        guard isRecorder else { return }
        // Not heard at all on this link: counted from when it was started, with 6 s for setting up.
        let from = heardAt ?? max(since + 6, audioOffAt)
        if t - from > Self.silentAfter, t - nudgedAt >= 2, nudges < Self.nudgesAllowed, nudges > 0 || mayClear() {
            let p = Vega.Packet.big(Vega.audio(nudges % 2 == 0))
            guard wire.ready(mac, for: p) else { return }
            nudgedAt = t
            nudges += 1
            if nudges == 1 { set(.polling, "Not answering status reads. Switching its audio on and off to clear it") }
            if nudges == Self.nudgesAllowed { onGivenUp?() }
            wire.write(p, to: mac)
        } else if nudges > 0, nudges % 2 == 0, let heardAt, t - heardAt < 0.6, t - nudgedAt > 1 {
            set(.polling, "Answering again after \(nudges) tries")
            nudges = 0
        }
    }
}
