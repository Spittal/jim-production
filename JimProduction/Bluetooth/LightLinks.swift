import CoreBluetooth
import Foundation

/// Neewer panels over CoreBluetooth: one link per added light. Owned by `Radio` and run on its
/// queue; the radio hands over every callback for a light's peripheral.
///
/// - Lights are known by CoreBluetooth's identifier (their adverts carry no MAC), connected from the
///   advert or straight from the identifier the system remembers.
/// - Commands go through a `LightSender` per light: paced, latest-value-wins, final value twice.
/// - Links can go half-dead with no disconnect (NeewerLite's finding): the signal strength is read
///   every 20 s, and three unanswered reads in a row drop and remake the link.
/// - Nothing is sent to a light on connect. Its state is unknown until the operator sets it.
final class LightLinks {
    static let service = CBUUID(string: Neewer.service)
    static let writeUUID = CBUUID(string: Neewer.writeCharacteristic)
    static let notifyUUID = CBUUID(string: Neewer.notifyCharacteristic)
    static let rssiEvery = 20.0
    static let rssiTimeout = 12.0
    static let rssiMissesAllowed = 3

    final class Link {
        let peripheral: CBPeripheral
        let record: DeviceRecord
        var phase = LinkPhase.connecting(attempt: 1)
        var attempt = 1
        var write: CBCharacteristic?
        var sender: LightSender?
        var lastRSSIAt = 0.0
        var rssiAskedAt: Double?
        var rssiMisses = 0

        init(_ p: CBPeripheral, _ r: DeviceRecord) {
            peripheral = p
            record = r
        }
    }

    private let central: () -> CBCentralManager
    private let now: () -> Double
    private let toFleet: (@escaping (Fleet) -> Void) -> Void
    private let queue: DispatchQueue
    private var wanted: [UUID: DeviceRecord] = [:]
    private var links: [UUID: Link] = [:]

    init(queue: DispatchQueue, central: @escaping () -> CBCentralManager, now: @escaping () -> Double,
         toFleet: @escaping (@escaping (Fleet) -> Void) -> Void) {
        self.queue = queue
        self.central = central
        self.now = now
        self.toFleet = toFleet
    }

    func owns(_ p: CBPeripheral) -> Bool { links[p.identifier] != nil }

    /// Connections held or being made, for the radio's link budget.
    var linkCount: Int { links.count }

    private func phase(_ link: Link, _ p: LinkPhase, _ note: String? = nil) {
        link.phase = p
        let id = link.record.mac
        toFleet { $0.linkChanged(id, p, note: note) }
    }

    private func note(_ link: Link, _ text: String) {
        let id = link.record.mac
        toFleet { $0.light(id)?.log.info(text) }
    }

    // MARK: From the radio

    /// The added lights. Drops links to removed ones and connects to the rest.
    func update(_ devices: [DeviceRecord]) {
        wanted = [:]
        for d in devices where d.kind == .light {
            if let id = UUID(uuidString: d.mac) { wanted[id] = d }
        }
        for (id, link) in links where wanted[id] == nil {
            central().cancelPeripheralConnection(link.peripheral)
            links[id] = nil
        }
        connectKnown()
    }

    /// Connects to added lights the system already knows, without waiting for an advert. A pending
    /// connect never times out: it completes when the light is on and in range.
    func connectKnown() {
        guard central().state == .poweredOn else { return }
        let missing = wanted.keys.filter { links[$0] == nil }
        for p in central().retrievePeripherals(withIdentifiers: Array(missing)) { connect(p) }
    }

    /// An added light has no working link: the radio keeps looking for it.
    var anyMissing: Bool { wanted.keys.contains { !(links[$0]?.phase.isLinked ?? false) } }

    func advertised(_ p: CBPeripheral) {
        if wanted[p.identifier] != nil, links[p.identifier] == nil { connect(p) }
    }

    func bluetoothDown(_ text: String) {
        for link in links.values { phase(link, .notSeen, text) }
        links = [:]
    }

    private func connect(_ p: CBPeripheral) {
        guard let record = wanted[p.identifier] else { return }
        let link = Link(p, record)
        links[p.identifier] = link
        central().connect(p)
        phase(link, .connecting(attempt: 1), "Connecting")
    }

    /// Sets the light's output, paced by its sender. Ignored with a note if it isn't ready.
    func set(_ id: String, to state: LightState) {
        guard let uuid = UUID(uuidString: id), let link = links[uuid], link.sender != nil else {
            toFleet { $0.light(id)?.log.warning("Not sent: the light isn't linked") }
            return
        }
        link.sender?.set(state)
    }

    // MARK: Schedule

    func tick() {
        let t = now()
        for link in links.values where link.phase.isLinked {
            send(link, at: t)
            watch(link, at: t)
        }
    }

    private func send(_ link: Link, at t: Double) {
        guard let ch = link.write, link.sender != nil else { return }
        let step = link.sender!.step(at: t, ready: link.peripheral.canSendWriteWithoutResponse)
        if let frame = step.frame { link.peripheral.writeValue(Data(frame), for: ch, type: .withoutResponse) }
        let id = link.record.mac
        if let settled = step.settled { toFleet { $0.lightDelivered(id, settled) } }
        if step.powerSilent { note(link, "Doesn't answer the power check, so power can't be confirmed. Commands still go out.") }
    }

    private func watch(_ link: Link, at t: Double) {
        if let asked = link.rssiAskedAt {
            guard t - asked > Self.rssiTimeout else { return }
            link.rssiAskedAt = nil
            link.rssiMisses += 1
            if link.rssiMisses >= Self.rssiMissesAllowed {
                link.rssiMisses = 0
                phase(link, .failed("Link stopped answering"), "No answer to \(Self.rssiMissesAllowed) signal checks in a row; dropping the link and reconnecting")
                central().cancelPeripheralConnection(link.peripheral)
            }
        } else if t - link.lastRSSIAt >= Self.rssiEvery {
            link.lastRSSIAt = t
            link.rssiAskedAt = t
            link.peripheral.readRSSI()
        }
    }

    // MARK: CoreBluetooth callbacks, for peripherals this owns

    func didConnect(_ p: CBPeripheral) {
        guard let link = links[p.identifier] else { return }
        link.write = nil
        link.sender = nil
        link.rssiAskedAt = nil
        link.rssiMisses = 0
        link.lastRSSIAt = now()
        phase(link, .discovering, link.attempt > 1 ? "Reconnected" : "Linked")
        p.discoverServices([Self.service])
    }

    func didDisconnect(_ p: CBPeripheral, error: Error?) {
        guard let link = links[p.identifier] else { return }
        link.write = nil
        link.sender = nil
        link.attempt += 1
        let why = error.map { ": \($0.localizedDescription)" } ?? ""
        phase(link, .connecting(attempt: link.attempt), "Link lost\(why). Reconnecting")
        central().connect(p)
    }

    func didFailToConnect(_ p: CBPeripheral, error: Error?) {
        guard let link = links[p.identifier] else { return }
        link.attempt += 1
        phase(link, .connecting(attempt: link.attempt), "Connect failed: \(error?.localizedDescription ?? "unknown"). Retrying")
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.links[p.identifier] === link else { return }
            self.central().connect(p)
        }
    }

    func didDiscoverServices(_ p: CBPeripheral) {
        guard let link = links[p.identifier] else { return }
        let services = p.services ?? []
        guard let s = services.first(where: { $0.uuid == Self.service }) else {
            phase(link, .failed("Not a Neewer light we know"), "No Neewer service (found \(services.map(\.uuid.uuidString).joined(separator: ", ")))")
            return
        }
        p.discoverCharacteristics([Self.writeUUID, Self.notifyUUID], for: s)
    }

    func didDiscoverCharacteristics(_ p: CBPeripheral, _ s: CBService) {
        guard let link = links[p.identifier] else { return }
        for ch in s.characteristics ?? [] {
            if ch.uuid == Self.writeUUID { link.write = ch }
            if ch.uuid == Self.notifyUUID { p.setNotifyValue(true, for: ch) }
        }
        guard link.write != nil else {
            phase(link, .failed("No command characteristic"), "The Neewer service has no command characteristic")
            return
        }
        guard let model = link.record.model else {
            phase(link, .polling, "Linked, but the model isn't known, so nothing will be sent")
            return
        }
        var sender = LightSender(model: model)
        sender.askPower()
        link.sender = sender
        phase(link, .polling, "Ready. Neewer control is untested on our lights: commands are paced at \(Int(1 / LightSender.interval)) a second")
    }

    func didUpdateValue(_ p: CBPeripheral, _ bytes: [UInt8]) {
        guard let link = links[p.identifier] else { return }
        let id = link.record.mac
        switch Neewer.parse(bytes) {
        case .power(let on):
            link.sender?.heardPower()
            let t = now()
            toFleet { $0.lightReported(id, on: on, at: t) }
        case .channel(let ch):
            note(link, "Reports channel \(ch)")
        case nil:
            note(link, "Sent something we don't know: \(bytes.hex)")
        }
    }

    func didReadRSSI(_ p: CBPeripheral, _ rssi: NSNumber, error: Error?) {
        guard let link = links[p.identifier] else { return }
        link.rssiAskedAt = nil
        guard error == nil else { return }
        link.rssiMisses = 0
        let id = link.record.mac, value = rssi.intValue
        toFleet { $0.lightSignal(id, rssi: value) }
    }
}
