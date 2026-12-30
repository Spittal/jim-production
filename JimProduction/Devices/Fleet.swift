import Foundation

/// A unit or light seen advertising.
struct Discovered: Identifiable {
    /// MAC for Deity units; the CoreBluetooth identifier for lights.
    let id: String
    let kind: DeviceKind
    let name: String
    let advert: DeityAdvert?
    var rssi: Int
    var seenAt: Double
}

/// A fleet-wide action waiting for the operator to confirm.
enum FleetAction: Identifiable, Hashable {
    case recordAll, stopAll, setClocks
    /// Stop one recorder: stopping is always a deliberate action.
    case stop(String)
    /// Sync every unit's timecode to this unit's.
    case syncTo(String)
    /// Set this one unit's timecode to the Mac's time of day.
    case setTimeOfDay(String)

    var id: Self { self }
}

/// Why Bluetooth can't be used.
enum BluetoothProblem: Equatable {
    case off, unauthorized, unsupported
}

/// Something the operator must see now: a recorder stopped or started without us, says REC but
/// isn't writing, went silent while recording, or ignored a command; a setting changed on the unit.
struct UrgentEvent: Identifiable, Hashable {
    let id = UUID()
    let mac: String
    let name: String
    let text: String
    let date: Date
}

/// Every device, its state and its log. The one model object; views read it, the radio and
/// replays feed it. All on the main thread.
///
/// This file: the device list, adding and joining, and what comes in from the radio. Commands are
/// in `Fleet+Commands.swift`, timecode in `Fleet+Timecode.swift`, the audio stream in `Fleet+Audio.swift`,
/// lights and scenes in `Lighting.swift`.
@Observable
final class Fleet: EngineListener {
    private(set) var library: Library
    private(set) var recorders: [Recorder] = []
    private(set) var timecodes: [TimecodeBox] = []
    private(set) var lights: [Light] = []
    var discovered: [String: Discovered] = [:]
    /// Bluetooth's state in words: "Bluetooth on", "Bluetooth is off", …
    var bluetooth = "Starting Bluetooth"
    /// Set while Bluetooth can't be used at all; the window shows it in place of the cards.
    var bluetoothProblem: BluetoothProblem?
    /// "Replaying demo1.log" when a capture log drives the fleet instead of Bluetooth.
    var replayText: String?
    /// Problems the operator must see now, shown as one alert until dismissed.
    var urgent: [UrgentEvent] = []
    /// Set when Devices.json could not be read. Nothing is saved until it is fixed.
    private(set) var libraryError: String?
    /// The kind of device the Add sheet is open for: set by the section buttons, toolbar and File menu.
    var adding: DeviceKind? {
        didSet { transport?.setDiscovery(adding != nil) }
    }
    /// The fleet-wide action the confirmation dialog is asking about.
    var confirming: FleetAction? {
        didSet {
            // The link takes a few seconds: start it while the operator reads the question.
            if case .syncTo(let mac) = confirming, canSync(through: mac) { transport?.prepareLink(mac) }
        }
    }
    /// The scene whose page should open: set by Add Scene and a scene's Edit.
    var editingScene: UUID?
    /// The recorder being listened to.
    var listening: String?
    /// The recorder whose page is open: it has the stream, for the waveform and live level.
    var viewing: String?
    /// App-wide events: Bluetooth, adding and removing devices.
    let log: DeviceLog
    /// Lighting scenes, saved in Scenes.json as they change.
    var scenes: [LightScene] = [] {
        didSet { scenesSaved() }
    }
    /// Set when Scenes.json could not be read. Scenes aren't saved until it is fixed.
    var scenesError: String?
    /// nil keeps scenes in memory: replays, tests, and `--fake-lights` (its scenes are for the fakes).
    @ObservationIgnored var scenesURL: URL?
    /// Set when Lights.json could not be read. The lights' settings aren't saved until it is fixed.
    var lightsError: String?
    /// nil keeps the lights' settings in memory (replays, tests).
    @ObservationIgnored var lightsURL: URL?
    @ObservationIgnored var lightsSaveQueued = false
    /// The scene change in progress.
    var fade: SceneFade?
    @ObservationIgnored var fadeTimer: Timer?
    /// Lights flashing to be found (`identify`).
    var identifying: Set<String> = []
    /// When each unit was last sent a join, and how many the app has started by itself since the
    /// unit last linked.
    @ObservationIgnored private var lastJoinAt: [String: Double] = [:]
    @ObservationIgnored private var autoJoins: [String: Int] = [:]
    /// The node id each unit last showed, and when.
    @ObservationIgnored private var shownNode: [String: (node: Int, at: Double)] = [:]
    /// Pairs of units already reported as sharing an id.
    @ObservationIgnored private var sharing: Set<Set<String>> = []
    /// The recorder with the audio stream, and since when.
    var audioMac: String?
    @ObservationIgnored var audioTurnFrom = 0.0
    /// When the current or last turn began, its second look included.
    @ObservationIgnored var audioCheckFrom = 0.0
    /// When the recorder with the stream was first seen linked and streaming this turn.
    @ObservationIgnored var audioLinkedAt: Double?
    /// Each unit's last reply of each kind, and when it first arrived.
    @ObservationIgnored private var lastReply: [String: (data: [UInt8], at: Double)] = [:]
    /// The current turn is the second look at a recorder whose first heard nothing.
    @ObservationIgnored var audioRechecking = false
    /// The stream is where it is because the operator is listening, not for a check.
    var audioPinned = false
    /// No audio check starts before this.
    @ObservationIgnored var audioRestUntil = 0.0
    @ObservationIgnored var audioStarvedNoteAt = -Double.infinity
    /// The mock panels behind `--fake-lights`.
    @ObservationIgnored var mockLights: MockLights?

    @ObservationIgnored var transport: Transport?
    @ObservationIgnored let clock: () -> Double
    /// A sync in progress. Observed: the sync buttons are off until it has gone out.
    struct SyncRun {
        enum Stage {
            /// Waiting for its source to be the only unit linked (`alone`).
            case connecting(until: Double, alone: Bool)
            /// Going out, and the units taking it.
            case sending(until: Double)
            /// Everything is back to normal while the units' timecode is measured.
            case checking(until: Double)
        }
        let mac: String
        /// Units with no fresh status when the operator said to sync anyway.
        let accepted: Set<String>
        var stage: Stage
        var tries = 1
        /// Units that haven't acknowledged it yet, and those that never did.
        var waiting: Set<String> = []
        var silent: Set<String> = []
    }
    var syncRun: SyncRun?
    /// Units whose timecode is being set, until it is read back.
    var timecodeSets: [String: TimecodeTarget] = [:]
    /// How the last sync or timecode set ended, shown at the foot of the window.
    struct Outcome: Equatable { let text: String; let ok: Bool; let at: Double }
    var outcome: Outcome?
    /// From asking for a sync until it is checked: no audio streams meanwhile.
    var syncing: Bool { syncRun != nil }
    /// From asking for a sync until the units have taken it. Checking the result after that holds nothing up.
    var sendingSync: Bool {
        switch syncRun?.stage {
        case .connecting, .sending: true
        case .checking, nil: false
        }
    }
    @ObservationIgnored let listener = Listener()
    @ObservationIgnored private let decoder = MonitorDecoder()
    @ObservationIgnored private let logDirectory: URL?
    @ObservationIgnored private let libraryURL: URL?

    /// `libraryURL` nil keeps the device list in memory (replays, tests).
    init(library: Library, libraryURL: URL?, logDirectory: URL?, clock: @escaping () -> Double) {
        self.library = library
        self.libraryURL = libraryURL
        self.logDirectory = logDirectory
        self.clock = clock
        log = DeviceLog(mac: "App", name: "App", directory: logDirectory)
        for d in library.devices { instantiate(d) }
    }

    /// The saved device list, Bluetooth clock, logs on disk.
    static func live() -> Fleet {
        var library = Library()
        var problem: String?
        do {
            if let saved = try Library.load() { library = saved }
        } catch {
            problem = "Can't read \(Library.url.path): \(error.localizedDescription). Fix or remove it; nothing will be saved until then."
        }
        let fleet = Fleet(library: library, libraryURL: Library.url, logDirectory: DeviceLog.directory,
                          clock: { ProcessInfo.processInfo.systemUptime })
        fleet.libraryError = problem
        if let problem { fleet.log.alarm(problem) }
        do {
            fleet.scenes = try SceneFile.load()?.scenes ?? []
            fleet.scenesURL = SceneFile.url
        } catch {
            fleet.scenesError = "Can't read \(SceneFile.url.path): \(error.localizedDescription). Fix or remove it; scenes won't be saved until then."
            fleet.log.alarm(fleet.scenesError!)
        }
        do {
            if let file = try LightFile.load() { fleet.restore(file) }
            fleet.lightsURL = LightFile.url
        } catch {
            fleet.lightsError = "Can't read \(LightFile.url.path): \(error.localizedDescription). Fix or remove it; what the lights were set to last time isn't known, and their settings won't be saved until then."
            fleet.log.alarm(fleet.lightsError!)
        }
        return fleet
    }

    func now() -> Double { clock() }

    // MARK: Devices

    private func instantiate(_ d: DeviceRecord) {
        switch d.kind {
        case .recorder:
            let r = Recorder(d, logDirectory: logDirectory)
            r.onUrgent = urgentHandler(r)
            recorders.append(r)
        case .timecode:
            let b = TimecodeBox(d, logDirectory: logDirectory)
            b.onUrgent = urgentHandler(b)
            // Longer than a run of lost readings, so measuring isn't dropped half way.
            b.onMeasuring = { [weak self] in self?.transport?.readBoxes(for: 15) }
            timecodes.append(b)
        case .light: lights.append(Light(d, logDirectory: logDirectory))
        }
    }

    private func urgentHandler(_ d: some DeityUnit) -> (String) -> Void {
        { [weak self, weak d] text in
            guard let self, let d else { return }
            self.urgent.append(UrgentEvent(mac: d.id, name: d.name, text: text, date: d.log.dateNow()))
        }
    }

    /// Simulated lights: listed, never saved or given to the radio.
    func addSimulated(_ list: [Light]) { lights += list }

    func recorder(_ mac: String) -> Recorder? { recorders.first { $0.id == mac } }
    func timecodeBox(_ mac: String) -> TimecodeBox? { timecodes.first { $0.id == mac } }
    func light(_ id: String) -> Light? { lights.first { $0.id == id } }
    /// A recorder or timecode box.
    func unit(_ mac: String) -> (any DeityUnit)? { recorder(mac) ?? timecodeBox(mac) }
    var units: [any DeityUnit] { recorders + timecodes }
    func name(of mac: String) -> String { unit(mac)?.name ?? mac }

    func isAdded(_ id: String) -> Bool { library.devices.contains { $0.mac == id } }

    /// Adds a unit seen advertising, in one step. The first Deity unit added sets the network. A
    /// unit on no network is given the lowest free node id and joined to ours: its card shows
    /// "Joining as node N" until it advertises on our network and links.
    func add(_ d: Discovered) {
        guard !isAdded(d.id) else { return }
        var node: Int?
        if let a = d.advert {
            if a.isUnconfigured {
                guard library.network != nil, let free = nextFreeNode() else { return }
                node = free
            } else {
                if library.network == nil {
                    library.network = a.network
                    log.info("Network set to \(a.network) from \(d.name)")
                }
                guard a.network == library.network else { return }
                node = a.node
                // Two units answering as one node can't be told apart or set separately.
                if let other = library.devices.first(where: { $0.node == a.node }) {
                    log.warning("\(d.name) advertises node \(a.node), which \(other.name) already has. One of them needs a Bluetooth reset and joining again.")
                }
            }
        }
        let model = d.kind == .light ? LightModel(advertName: d.name) : nil
        let record = DeviceRecord(kind: d.kind, mac: d.id, node: node, name: d.name, model: model)
        library.devices.append(record)
        instantiate(record)
        log.info("Added \(d.name) (\(d.id)\(node.map { ", node \($0)" } ?? "")\(model.map { ", \($0.text)" } ?? ""))")
        if d.kind == .light, model == nil { light(d.id)?.log.warning("Model not recognised from the name \"\(d.name)\": it won't be sent commands") }
        librarySaved()
        if d.advert?.isUnconfigured == true { join(d.id) }
    }

    func remove(_ id: String) {
        if let l = light(id), l.simulated {
            lights.removeAll { $0.id == id }
            mockLights?.remove(id)
            for i in scenes.indices { scenes[i].lights[id] = nil }
            log.info("Removed simulated \(l.name)")
            return
        }
        guard let record = library.devices.first(where: { $0.mac == id }) else { return }
        if record.kind == .light, scenes.contains(where: { $0.lights[id] != nil }) {
            for i in scenes.indices { scenes[i].lights[id] = nil }
        }
        library.devices.removeAll { $0.mac == id }
        if library.timecodeReference == id { library.timecodeReference = nil }
        recorders.removeAll { $0.id == id }
        timecodes.removeAll { $0.id == id }
        lights.removeAll { $0.id == id }
        closePage(id)
        log.info("Removed \(record.name) (\(id))")
        librarySaved()
        if record.kind == .light { lightSettingsChanged() }
    }

    /// An added unit seen advertising as on no network in the last 30 s: just added, or reset.
    func resetAdvert(_ mac: String) -> Discovered? {
        guard isAdded(mac), let d = discovered[mac], let a = d.advert, a.isUnconfigured, now() - d.seenAt < 30 else { return nil }
        return d
    }

    /// Who else holds `mac`'s saved node id: another added unit, or one advertising it on our network.
    func nodeHolder(for mac: String) -> String? {
        guard let node = library.devices.first(where: { $0.mac == mac })?.node else { return "no saved node id" }
        if let other = library.devices.first(where: { $0.mac != mac && $0.node == node }) { return other.name }
        if let d = discovered.values.first(where: { $0.id != mac && $0.advert.map { $0.network == library.network && $0.node == node } ?? false }) {
            return d.name
        }
        return nil
    }

    /// Puts an added unit that advertises as on no network onto ours: right after Add, by itself
    /// when the unit turns up reset (`autoJoin`), or from its page. Node ids are the app's to hand
    /// out (owner, 18 Dec 2026): a unit keeps its saved id unless another unit now has it, in which
    /// case it gets the lowest free one. The id is saved before it is sent, so no other unit can be
    /// given it meanwhile.
    func join(_ mac: String) {
        guard let d = unit(mac), let network = library.network,
              resetAdvert(mac) != nil, !d.link.isJoining else { return }
        var node = d.record.node ?? 0
        if let holder = nodeHolder(for: mac) {
            guard let free = nextFreeNode() else {
                d.log.warning("Not joined: \(node == 0 ? holder : "node \(node) is held by \(holder)") and no node id is free")
                return
            }
            d.log.info(node == 0 ? "It has \(holder): using node \(free)" : "Node \(node) is now held by \(holder); using node \(free)")
            node = free
            setNode(d, free)
        }
        lastJoinAt[mac] = now()
        d.link = .joining(node: node)
        d.log.command("Joining network \(network) as node \(node)")
        log.command("Joining \(d.name) (\(mac)) to \(network) as node \(node)")
        transport?.join(mac: mac, network: network, node: node)
    }

    /// The lowest node id no known unit holds: not in the device list and not seen advertising on our network.
    func nextFreeNode() -> Int? {
        var used = Set(library.devices.compactMap(\.node))
        for d in discovered.values { if let a = d.advert, a.network == library.network { used.insert(a.node) } }
        return (1...24).first { !used.contains($0) }
    }

    /// The unit the others' timecode is compared with, or nil for none. Changes nothing on any unit.
    func setTimecodeReference(_ mac: String?) {
        guard mac != library.timecodeReference else { return }
        library.timecodeReference = mac
        log.info(mac.map { "Timecode reference: \(name(of: $0))" } ?? "No timecode reference")
        librarySaved()
    }

    private func librarySaved() {
        transport?.update(network: library.network, devices: library.devices)
        guard let libraryURL, libraryError == nil else { return }
        do { try library.save(to: libraryURL) } catch { log.alarm("Couldn't save the device list: \(error.localizedDescription)") }
    }

    /// Keeps the saved name in step with the unit's own.
    private func rename(_ d: any DeityUnit, to name: String) {
        guard let i = library.devices.firstIndex(where: { $0.mac == d.id }), library.devices[i].name != name else { return }
        library.devices[i].name = name
        d.record.name = name
        librarySaved()
    }

    /// Moves a device to just before another of the same kind, or to the end. The order is saved.
    func move(_ mac: String, before target: String?) {
        guard mac != target, let from = library.devices.firstIndex(where: { $0.mac == mac }) else { return }
        let d = library.devices.remove(at: from)
        let to = target.flatMap { t in library.devices.firstIndex { $0.mac == t } } ?? library.devices.endIndex
        library.devices.insert(d, at: to)
        func reorder<T: Identifiable>(_ list: inout [T]) where T.ID == String {
            let order = library.devices.map(\.mac)
            list.sort { (order.firstIndex(of: $0.id) ?? 0) < (order.firstIndex(of: $1.id) ?? 0) }
        }
        reorder(&recorders)
        reorder(&timecodes)
        reorder(&lights)
        librarySaved()
    }

    // MARK: Input

    /// One notification from the link to `link` (a MAC, or a replay's MAC tail). Node replies are
    /// matched to units by the MAC tail they carry; everything else belongs to the linked recorder.
    func ingest(link: String, _ bytes: [UInt8], at t: Double) {
        let linked = recorders.first { $0.id.hasSuffix(link) }
        switch Incoming.parse(bytes) {
        case .reply(let r):
            guard let d = units.first(where: { $0.record.matches(macTail: r.macTail) }) else { return }
            // Every link hears every reply, and the mesh repeats them: the same bytes again
            // within a second are the same reading, and must not make old status look new.
            // (Timecode runs in every status block, so two real readings never match.)
            let key = "\(d.id) \(r.header)"
            if let last = lastReply[key], last.data == r.data, t - last.at < 1, t >= last.at { return }
            lastReply[key] = (r.data, t)
            // A unit's replies on its own link don't always carry the outer sum (finding 192).
            if r.addressIsSure || d.id.hasSuffix(link) { follow(d, node: r.node, at: t) }
            d.receive(r, at: t)
            if let name = d.reading(.name) { rename(d, to: name) }
        case .audio(let seq, let block):
            guard let rec = linked else { return }
            let levels = BlockLevels(decoder.decode(block))
            rec.apply(audioSeq: seq, levels: levels, at: t)
            if listening == rec.id { listener.play(levels.samples) }
        case .live(let big):
            linked?.checkingSettings { linked?.apply(big: big, at: t) }
        case .track(let track):
            linked?.checkingSettings { linked?.apply(track: track) }
        case .damaged:
            linked?.noteDamaged()
        case .identified, .other:
            break
        }
    }

    func advert(_ d: Discovered) {
        discovered[d.id] = d
        if let l = light(d.id) {
            l.rssi = d.rssi
            l.seenAt = d.seenAt
        }
        if let a = d.advert, a.network == library.network, let u = unit(d.id) { follow(u, node: a.node, at: d.seenAt) }
        autoJoin(d)
    }

    /// Commands go to a node id, and Sidus or a reset can give a unit another one. The unit's own word on
    /// it counts: a stale id would send this unit's commands to whichever unit has it now.
    private func follow(_ d: any DeityUnit, node: Int, at t: Double) {
        guard (1...24).contains(node) else { return }
        shownNode[d.id] = (node, t)
        guard !d.link.isJoining else { return }
        for other in units where other.id != d.id && other.record.node == node {
            if let s = shownNode[other.id], s.node == node, t - s.at < 120 {
                // Both really have it, or the other has moved and hasn't been heard since.
                if sharing.insert([d.id, other.id]).inserted {
                    let text = "\(d.name) and \(other.name) both have node id \(node): a command to one reaches both. Bluetooth reset one of them"
                    d.log.warning(text)
                    other.log.warning(text)
                }
                continue
            }
            other.log.warning("Node id \(node) is now \(d.name)'s. Nothing is sent here until this unit is seen with its new one")
            setNode(other, nil)
        }
        guard d.record.node != node else { return }
        d.log.info("Its node id is now \(node)\(d.record.node.map { ", was \($0)" } ?? "")")
        setNode(d, node)
    }

    private func setNode(_ d: any DeityUnit, _ node: Int?) {
        guard let i = library.devices.firstIndex(where: { $0.mac == d.id }) else { return }
        library.devices[i].node = node
        d.record.node = node
        librarySaved()
    }

    static let autoJoinTries = 3
    static let autoJoinEvery = 15.0

    /// An added unit advertising as on no network (a join that didn't take, or a Bluetooth reset)
    /// is joined again without being asked: up to three tries, 15 s apart, until it links. After
    /// that its page still offers Join.
    private func autoJoin(_ d: Discovered) {
        guard d.advert?.isUnconfigured == true, let u = unit(d.id), !u.link.isJoining,
              autoJoins[d.id, default: 0] < Self.autoJoinTries,
              now() - (lastJoinAt[d.id] ?? -.infinity) >= Self.autoJoinEvery else { return }
        autoJoins[d.id, default: 0] += 1
        u.log.info("Advertising as on no network: joining it again (try \(autoJoins[d.id] ?? 1) of \(Self.autoJoinTries))")
        join(d.id)
    }

    func linkChanged(_ mac: String, _ phase: LinkPhase, note: String?) {
        if phase.isLinked { autoJoins[mac] = nil }
        if let d = unit(mac) {
            if let r = d as? Recorder, r.link.isLinked, !phase.isLinked { r.linkDown() }
            if let r = d as? Recorder, phase == .streaming, r.link != .streaming { r.streamingFrom = now() }
            d.link = phase
            if let note {
                if case .failed = phase { d.log.warning(note) } else { d.log.info(note) }
            }
        } else if let l = light(mac) {
            lightLinkChanged(l, phase, note: note)
        }
    }

    func note(_ mac: String?, _ level: LogEntry.Level, _ text: String) {
        if let mac { unit(mac)?.log.add(level, text) } else { log.add(level, text) }
    }

    func raise(_ mac: String, _ text: String) { unit(mac)?.raise(text) }

    /// Twice a second: log health changes, move a sync and the audio stream on.
    func tick() {
        let t = now()
        advanceSync()
        if let o = outcome, o.ok, t - o.at > 12 { outcome = nil }
        rotateAudio(at: t)
        for d in units { d.expireSettings(now: t) }
        for r in recorders {
            r.noteHealth(r.health(now: t), at: t)
        }
    }
}
