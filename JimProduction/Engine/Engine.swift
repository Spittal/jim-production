import Foundation

/// Talks to the Deity units: who holds a link, what is read and when, the audio stream, joining, and
/// commands with their confirmation and retries. It knows nothing of CoreBluetooth (`Wire`) or of the
/// app (`EngineListener`), so the tests run it against a fake mesh that loses frames.
///
/// Not thread-safe: everything is called on one queue. `tick` runs 20 times a second.
final class Engine: Transport {
    static let tickEvery = 0.05
    /// Silent this long through the mesh while the others answer: it is given a link.
    static let meshSilentAfter = 15.0

    private unowned let wire: Wire
    private let now: () -> Double
    private let wall: () -> Date
    private let report: (@escaping (EngineListener) -> Void) -> Void

    private var network: NetworkID?
    /// Added Deity units by MAC, and in the order they come first for a link: recorders, then boxes.
    private var wanted: [String: DeviceRecord] = [:]
    private var order: [DeviceRecord] = []
    private var links: [String: UnitLink] = [:]
    private var plan = LinkPlan()
    private var schedule = ReadSchedule()
    private var joins = Joins()
    private lazy var commands = CommandQueue(carrier: self, now: now, wall: wall) { [weak self] command, mac, result in
        self?.report { _ in command.done(mac, result) }
    }

    /// When each unit's status last arrived, by any link.
    private var heardAt: [String: Double] = [:]
    /// Units whose last status said they were recording.
    private var rolling: Set<String> = []
    private var advertAt: [String: Double] = [:]
    /// Units that have shown their node id since launch, by a reply or an advert.
    private var shown: Set<String> = []
    /// The network each unit last advertised. An added unit is only linked while this is ours.
    private var advertNetwork: [String: NetworkID] = [:]
    /// Added units last seen advertising off our network, and the network they showed.
    private var offNetwork: [String: NetworkID] = [:]
    /// How many times a unit the mesh stopped reaching has been given a link.
    private var rescues: [String: Int] = [:]
    /// The recorder whose stream is wanted.
    private var audioMac: String?

    private var lastBalance = -Double.infinity
    private var discovery = false
    private var scanning = false
    private var searching = false
    /// Since when an entry place has been empty.
    private var incompleteSince: Double?
    /// Until when to scan for units the Mac doesn't know how to connect to.
    private var findUntil = 0.0

    init(wire: Wire, now: @escaping () -> Double, wall: @escaping () -> Date, report: @escaping (@escaping (EngineListener) -> Void) -> Void) {
        self.wire = wire
        self.now = now
        self.wall = wall
        self.report = report
        incompleteSince = now()
    }

    private func log(_ mac: String?, _ level: LogEntry.Level, _ text: String) { report { $0.note(mac, level, text) } }

    /// Every link event in words, for the trace.
    var onPhase: ((_ mac: String, _ text: String) -> Void)?

    // MARK: What the app asks (`Transport`)

    func setDiscovery(_ on: Bool) { discovery = on }

    func update(network: NetworkID?, devices: [DeviceRecord]) {
        self.network = network
        let units = devices.filter { $0.kind != .light }
        let before = wanted
        wanted = Dictionary(units.map { ($0.mac, $0) }) { a, _ in a }
        order = units.filter { $0.kind == .recorder } + units.filter { $0.kind == .timecode }
        for (mac, link) in links {
            if let r = wanted[mac] { link.record = r } else { release(mac) }
        }
        for (mac, r) in wanted where before[mac] != nil && before[mac]?.node != r.node {
            // No id of its own any more: what is waiting for it would reach another unit.
            if let node = r.node { commands.renumber(mac, to: node) } else { commands.drop(mac, because: "its node id isn't known") }
        }
        for mac in before.keys where wanted[mac] == nil {
            heardAt[mac] = nil
            rolling.remove(mac)
            commands.drop(mac, because: "it was removed")
        }
    }

    func send(_ command: Command) { commands.add(command, at: now()) }

    func join(mac: String, network: NetworkID, node: Int) {
        guard joins[mac] == nil else { return }
        guard wire.canConnect(mac) else {
            report { $0.linkChanged(mac, .failed("Not seen"), note: "Can't join: it is no longer advertising") }
            return
        }
        // A link left from before a reset: this connection is only for the network config.
        if links[mac] != nil { release(mac) }
        joins.add(mac, .init(network: network, node: node, askedAt: now()))
        offNetwork[mac] = nil
        report { $0.linkChanged(mac, .joining(node: node), note: nil) }
    }

    func setSolo(_ mac: String?) {
        plan.setSolo(mac, at: now())
        balance(at: now())
    }

    func prepareLink(_ mac: String) {
        plan.want(mac, until: now() + 20)
        balance(at: now())
    }

    func readBoxes(for seconds: Double) { schedule.readBoxes(until: now() + seconds) }

    func setAudio(_ mac: String?) {
        audioMac = mac
        for link in links.values { link.setStreams(link.mac == mac, at: now()) }
        balance(at: now())
    }

    // MARK: Closing

    private var closing: (disconnectAt: Double, limit: Double, done: () -> Void)?
    private var disconnected = false

    /// Before the app quits: stop asking, turn off any stream, give the units a second to finish what
    /// they're relaying (or `afterStream` after a stream), then close each link and wait up to 3 s for
    /// it. Quitting with links held and traffic in flight is the one thing two units were doing when
    /// they stopped answering for good (session 20). Whether closing cleanly prevents it isn't known.
    func close(then done: @escaping () -> Void) {
        guard closing == nil else { return }
        let t = now()
        wire.scan(false)
        commands.drop(nil, because: "the app is quitting")
        for link in links.values { link.stopForGood(at: t) }
        let last = links.values.map(\.audioOffAt).max() ?? -.infinity
        let at = t + max(1, min(LinkPlan.afterStream, LinkPlan.afterStream - (t - last)))
        closing = (at, at + 3, done)
    }

    private func finishClosing(_ c: (disconnectAt: Double, limit: Double, done: () -> Void), at t: Double) {
        guard t >= c.disconnectAt else { return }
        if !disconnected {
            disconnected = true
            for (mac, link) in links {
                wire.disconnect(mac)
                if !link.phase.isLinked { links[mac] = nil }
            }
        }
        if links.isEmpty || t > c.limit {
            closing = (.infinity, .infinity, {})
            report { _ in c.done() }
        }
    }

    // MARK: Every tick

    func tick() {
        let t = now()
        if let closing { finishClosing(closing, at: t); return }
        guard wire.isOn, let net = network else { updateScan(at: t); return }
        let quiet = plan.isQuiet(links: links.count)
        for link in links.values.sorted(by: { $0.mac < $1.mac }) {
            link.tick(at: t, net: net, quiet: quiet) { mayClear(link, at: t) }
        }
        commands.tick(at: t, net: net)
        if !quiet { readMesh(net, at: t) }
        advanceJoins(at: t)
        // A sync waits on this at each step.
        if t - lastBalance >= (plan.solo == nil ? 1 : 0.1) {
            balance(at: t)
            updateScan(at: t)
        }
    }

    /// Only one unit at a time is cleared, only while most of the others answer (when every link goes
    /// quiet together the cause is elsewhere, and audio-on to them all made it far worse, session 18),
    /// and only with no stream wanted: a stuck unit is cleared by its own next turn instead.
    private func mayClear(_ link: UnitLink, at t: Double) -> Bool {
        guard audioMac == nil, !links.values.contains(where: \.isBeingCleared) else { return false }
        let others = links.values.filter { $0 !== link && $0.isRecorder && $0.phase == .polling }
        return others.filter { $0.isAnswering(at: t) }.count * 4 >= others.count * 3
    }

    /// Asks the units with no link, through the entry units in turn.
    private func readMesh(_ net: NetworkID, at t: Double) {
        guard schedule.isDue(at: t) else { return }
        // A solo box is the only link there is, so it passes reads on too.
        let ways = relays(at: t)
        guard !ways.isEmpty, let via = links[ways[schedule.round % ways.count]] else { return }
        let unlinked = order.filter { $0.node != nil && !(links[$0.mac]?.phase.isLinked ?? false) }
        let asks = schedule.next(at: t, recorders: unlinked.filter { $0.kind == .recorder }.compactMap(target),
                                 boxes: unlinked.filter { $0.kind == .timecode }.compactMap(target), spare: spareNodes(at: t))
        via.relay(asks.map { .write(.live(Vega.read($0.0, net: net, nodes: $0.1)), gap: 0.25) })
    }

    /// Ids no unit heard lately has, while some unit isn't being heard.
    private func spareNodes(at t: Double) -> [Int] {
        let heard = order.filter { r in
            links[r.mac] != nil || heardAt[r.mac].map { t - $0 < (r.kind == .timecode ? TimecodeBox.staleAfter : 30) } ?? false
        }
        guard heard.count < order.count else { return [] }
        return Vega.allNodes.filter { n in !heard.contains { $0.node == n } }
    }

    private func target(_ r: DeviceRecord) -> Target? { r.node.map { Target(mac: r.mac, node: $0) } }

    /// Links that can pass frames on now, in order. Ones that have gone quiet themselves come into it
    /// only if there is no other.
    private func relays(at t: Double) -> [String] {
        let able = links.values.filter { $0.canRelay }.sorted { $0.mac < $1.mac }
        let recorders = able.filter(\.isRecorder)
        let pool = recorders.isEmpty ? able : recorders
        let answering = pool.filter { $0.isAnswering(at: t) }
        return (answering.isEmpty ? pool : answering).map(\.mac)
    }

    // MARK: Links

    private func changed(_ link: UnitLink, _ phase: LinkPhase, _ text: String?) {
        let mac = link.mac
        onPhase?(mac, phase.text + (text.map { ": " + $0 } ?? ""))
        report { $0.linkChanged(mac, phase, note: text) }
    }

    private func connect(_ r: DeviceRecord, at t: Double) {
        let link = UnitLink(r, wire: wire, streams: r.mac == audioMac, at: t) { [weak self] in self?.changed($0, $1, $2) }
        link.nodeIsKnown = shown.contains(r.mac)
        link.onGivenUp = { [weak self, mac = r.mac] in
            self?.plan.givenUp.insert(mac)
            // It can go on recording like this (MIC 9 did, 18 Dec 2026), but we can't see it: an alarm.
            self?.report { $0.raise(mac, "Not taking Bluetooth commands, so its status can't be read. Switch the unit off and on") }
        }
        links[r.mac] = link
        link.set(.connecting(attempt: 1), "Connecting")
        wire.connect(r.mac, listen: true)
    }

    private func release(_ mac: String) {
        links[mac] = nil
        wire.disconnect(mac)
    }

    /// Units that can be linked to: linked already, wanted by something, or heard lately (through the mesh
    /// or by an advert on our network).
    private func candidates(at t: Double) -> [DeviceRecord] {
        order.filter { r in
            guard r.node != nil, joins[r.mac] == nil else { return false }
            if links[r.mac] != nil { return true }
            guard wire.canConnect(r.mac), advertNetwork[r.mac] == nil || advertNetwork[r.mac] == network else { return false }
            if plan.isWanted(r.mac, at: t) { return true }
            let lately = r.kind == .timecode ? TimecodeBox.staleAfter : 10
            // The radio may look for adverts only once in 30 s.
            return heardAt[r.mac].map { t - $0 < lately } ?? false || advertAt[r.mac].map { t - $0 < 45 } ?? false
        }
    }

    private func balance(at t: Double) {
        guard closing == nil, wire.isOn, network != nil else { return }
        lastBalance = t
        noteMeshSilence(at: t)
        let budget = LinkPlan.maxLinks - wire.otherLinks - (joins.connecting ? 1 : 0)
        let choice = plan.choose(candidates(at: t), links: links, audio: audioMac, budget: budget, at: t)
        for (mac, _) in links where !choice.hold.contains(mac) {
            release(mac)
            heardAt[mac] = t
            report { $0.linkChanged(mac, .relayed, note: "Link no longer needed: released. Status comes through the mesh.") }
        }
        for r in order where choice.hold.contains(r.mac) && links[r.mac] == nil && wire.canConnect(r.mac) { connect(r, at: t) }
        for link in links.values { link.entry = choice.entries.contains(link.mac) }
        if let mac = choice.alone { report { $0.soloReady(mac) } }
    }

    /// A recorder with no link whose status has stopped coming through the mesh, while most of the
    /// others' still comes, is given a link of its own: for a minute the first time, ten after that.
    private func noteMeshSilence(at t: Double) {
        let relayed = order.filter { r in
            r.kind == .recorder && r.node != nil && links[r.mac] == nil && !plan.isWanted(r.mac, at: t) && !plan.givenUp.contains(r.mac)
                && advertNetwork[r.mac] == network && (advertAt[r.mac].map { t - $0 < 45 } ?? false)
        }
        for r in relayed where heardAt[r.mac] == nil { heardAt[r.mac] = t }
        let fresh = relayed.filter { t - (heardAt[$0.mac] ?? t) < UnitLink.answering }.count
        guard relayed.count >= 2, fresh * 2 >= relayed.count,
              let mac = relayed.first(where: { t - (heardAt[$0.mac] ?? t) > Self.meshSilentAfter })?.mac else { return }
        rescues[mac, default: 0] += 1
        let hold = rescues[mac] == 1 ? 60.0 : 600.0
        plan.want(mac, until: t + hold)
        log(mac, .warning, "No status through the mesh for \(Int(Self.meshSilentAfter)) s while other microphones answer: linking to it directly for \(Int(hold / 60)) min")
    }

    // MARK: Joining

    private func advanceJoins(at t: Double) {
        for (mac, why) in joins.expired(at: t) {
            wire.disconnect(mac)
            offNetwork[mac] = advertNetwork[mac]
            report { $0.linkChanged(mac, .failed("Not on any network"), note: why) }
        }
        // Closed a second after the config went out, so the unit advertises again, on our network.
        for mac in joins.toClose(at: t) { wire.disconnect(mac) }
        guard let next = joins.next, wire.canConnect(next) else { return }
        joins.connecting(next, at: t)
        // Make room first: a 16th connection stalls every link (finding 135).
        balance(at: t)
        wire.connect(next, listen: false)
    }

    // MARK: Scanning

    /// Scanning takes radio time from the links (session 17). So all the time only while it is needed:
    /// the Add sheet, a join, a unit missing for under a minute, one that can't be connected to until its
    /// advert is heard. Otherwise 5 s in every 30, for units that are off or have left the network.
    private func updateScan(at t: Double) {
        guard wire.isOn else { scanning = false; return }
        let units = order.filter { $0.node != nil }
        let target = min(LinkPlan.entries, units.filter { $0.kind == .recorder }.count, max(0, LinkPlan.maxLinks - wire.otherLinks))
        let complete = links.values.filter(\.phase.isLinked).count >= target && !wire.otherMissing
        if complete { incompleteSince = nil } else if incompleteSince == nil { incompleteSince = t }
        let lost = units.contains { !wire.canConnect($0.mac) && (t < findUntil || plan.isWanted($0.mac, at: t)) }
        let search = discovery || !joins.isEmpty || lost || incompleteSince.map { t - $0 < 60 } ?? false
        if search != searching {
            searching = search
            log(nil, .info, search ? "Scanning for units" : "Scanning now and then, for units that are off or have left the network")
        }
        let want = search || t.truncatingRemainder(dividingBy: 30) < 5
        guard want != scanning else { return }
        scanning = want
        wire.scan(want)
    }

    // MARK: What the wire reports

    func bluetoothOn() {
        scanning = false
        findUntil = now() + 60
        updateScan(at: now())
    }

    func bluetoothOff(_ text: String) {
        for (mac, _) in links { report { $0.linkChanged(mac, .notSeen, note: text) } }
        links = [:]
        scanning = false
    }

    func advertised(_ a: DeityAdvert) {
        advertAt[a.mac] = now()
        advertNetwork[a.mac] = a.network
        if a.network == network { shown.insert(a.mac); links[a.mac]?.nodeIsKnown = true } else { shown.remove(a.mac) }
        if a.network == network, let j = joins[a.mac] {
            joins.remove(a.mac)
            let text = "On network \(a.network) as node \(a.node)" + (a.node == j.node ? "" : ", not node \(j.node) as sent")
            report { $0.linkChanged(a.mac, .notSeen, note: text) }
        }
        noteNetwork(a)
    }

    /// An added unit advertising off our network can't link: say so once, rather than nothing.
    private func noteNetwork(_ a: DeityAdvert) {
        guard wanted[a.mac] != nil, joins[a.mac] == nil, let net = network else { return }
        guard a.network != net else { offNetwork[a.mac] = nil; return }
        guard offNetwork[a.mac] != a.network, !(links[a.mac]?.phase.isLinked ?? false) else { return }
        offNetwork[a.mac] = a.network
        let why = a.isUnconfigured ? "Not on any network" : "On another network (\(a.network))"
        let text = a.isUnconfigured
            ? "Advertising as not on any network, as after a Bluetooth reset. It can't link until it rejoins \(net)."
            : "Advertising on network \(a.network), not ours (\(net)). It can't link from here."
        report { $0.linkChanged(a.mac, .failed(why), note: text) }
    }

    func connected(_ mac: String) {
        if joins[mac] != nil, links[mac] == nil {
            log(mac, .info, "Linked to send the network config")
        } else if closing == nil, let link = links[mac] {
            link.connected(at: now())
        } else {
            // Not wanted any more, or quitting. Held open, the unit would stop advertising and couldn't be
            // added or joined.
            wire.disconnect(mac)
        }
    }

    func writable(_ mac: String) {
        guard links[mac] == nil else { links[mac]?.canWrite(); return }
        guard let j = joins[mac], j.sentAt == nil, let tail = [UInt8](hex: String(mac.suffix(6))) else { return }
        wire.write(.live(Vega.configure(j.network, macTail: tail, node: j.node)), to: mac)
        joins.sent(mac, at: now())
        log(mac, .command, "Sent network \(j.network), node \(j.node). Waiting for it to advertise on our network")
    }

    func hears(_ mac: String, big: Bool) { links[mac]?.hears(big: big) }

    func disconnected(_ mac: String, why: String?) {
        guard let link = links[mac] else { return }
        guard closing == nil else { links[mac] = nil; return }
        link.lost("Link lost\(why.map { ": \($0)" } ?? ""). Reconnecting", at: now())
        // A pending connect never times out: it completes when the unit is back in range.
        wire.connect(mac, listen: true)
    }

    func connectFailed(_ mac: String, why: String?) {
        guard let link = links[mac] else { return }
        link.lost("Connect failed: \(why ?? "unknown"). Retrying", at: now())
        wire.connect(mac, listen: true)
    }

    func received(_ bytes: [UInt8], from mac: String) {
        guard let link = links[mac] else { return }
        let t = now(), incoming = Incoming.parse(bytes)
        if link.isIdentifying, case .identified(let net, let ok) = incoming {
            if net == network, ok {
                link.identified(ok: true, net: net)
            } else {
                link.set(.failed("Not on our network"), "The unit refused network \(network?.description ?? "?") (reply \(bytes.hex)): it is probably no longer on it")
                // It isn't tried again until it advertises on ours.
                advertNetwork[mac] = .unconfigured
                release(mac)
            }
            return
        }
        // The app hears it first, so a command's result never arrives before the reading that proves it.
        report { $0.ingest(link: mac, bytes, at: t) }
        // Only a unit's own status counts as it answering: every link hears every unit's replies.
        var about: String?
        switch incoming {
        case .audio: link.heardAudio(at: t)
        case .reply(let r):
            let tail = r.macTail.hex
            about = mac.hasSuffix(tail) ? mac : wanted.keys.first { $0.hasSuffix(tail) }
            if let about, r.addressIsSure || about == mac { shown.insert(about) }
        case .live: about = mac
        // Not a sign of status coming back: a stuck unit can still answer these (finding 155).
        case .track: commands.heard(incoming, from: mac, at: t, date: wall())
        case .identified, .damaged, .other: break
        }
        guard let about else { return }
        if about == mac { link.heard(at: t) }
        heardAt[about] = t
        plan.givenUp.remove(about)
        if case .block(let block)? = incoming.read { schedule.heard(about, block, at: t) }
        if let state = UnitReadings(incoming).state {
            if state == .recording { rolling.insert(about) } else { rolling.remove(about) }
        }
        commands.heard(incoming, from: about, at: t, date: wall())
    }
}

extension Engine: CommandCarrier {
    func isResting(_ mac: String) -> Bool { links[mac].map { $0.isResting && !$0.stopping } ?? false }
    func isReading(_ mac: String) -> Bool { links[mac]?.phase == .reading }
    func isLinked(_ mac: String) -> Bool { links[mac]?.phase.isLinked ?? false }
    func relays() -> [String] { relays(at: now()) }
    func allResting() -> [String] { links.keys.filter(isResting).sorted() }
    func want(_ mac: String, until t: Double) { plan.want(mac, until: t) }
    func carry(_ steps: [UnitLink.Step], on mac: String) { links[mac]?.command(steps) }
    func lastHeard(_ mac: String) -> Double? { heardAt[mac] }
    func isRolling(_ mac: String) -> Bool { rolling.contains(mac) }
    func name(_ mac: String) -> String { wanted[mac]?.name ?? mac }
    func note(_ mac: String, _ level: LogEntry.Level, _ text: String) { log(mac, level, text) }
}
