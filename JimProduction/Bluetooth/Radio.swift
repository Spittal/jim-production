import CoreBluetooth
import Foundation
import os

/// CoreBluetooth, and nothing else: finds peripherals, connects, writes, and hands what arrives to the
/// `Engine`, which decides everything about Deity units. Neewer lights are handed to `LightLinks`.
/// Runs on its own queue; what the engine reports goes to the fleet on the main thread, in order.
final class Radio: NSObject, Transport {
    private static let deityWrite = CBUUID(string: "FF02")
    private static let deityNotify = CBUUID(string: "FF03")
    private static let bigPacket = CBUUID(string: "7FCB")
    private static let services = [CBUUID(string: "FF01"), CBUUID(string: "7FD3")]

    private let queue = DispatchQueue(label: "jim-production.radio", qos: .userInitiated)
    private var central: CBCentralManager!
    private weak var fleet: Fleet?
    private var engine: Engine!
    private var lights: LightLinks!
    private var timer: DispatchSourceTimer?
    /// `--trace FILE`: every frame written and received, every link event and one advert a second per
    /// unit, one line each.
    private let tracer = CommandLine.arguments.firstIndex(of: "--trace").flatMap { i in
        i + 1 < CommandLine.arguments.count ? Tracer(path: CommandLine.arguments[i + 1]) : nil
    }

    private var macs: [UUID: String] = [:]
    private var peripherals: [String: CBPeripheral] = [:]
    /// Connections made to listen, not only to write a network config.
    private var listening: Set<String> = []
    private var chars: [String: [CBUUID: CBCharacteristic]] = [:]
    private var notReadySince: [String: Double] = [:]
    private var lastAdvertPost: [String: Double] = [:]
    /// The Mac's own identifier for each unit, kept between launches, so a unit can be connected to
    /// without waiting to hear its advert. ATEM's was heard twice in three minutes, and a sync to it
    /// failed because it hadn't been heard since launch (finding 183).
    private var known = UserDefaults.standard.dictionary(forKey: "peripherals") as? [String: String] ?? [:]
    private var names: [String: String] = [:]

    init(fleet: Fleet) {
        self.fleet = fleet
        super.init()
        engine = Engine(wire: self, now: { ProcessInfo.processInfo.systemUptime }, wall: { Date() }) { [weak self] tell in
            self?.toFleet { tell($0) }
        }
        engine.onPhase = { [weak self] mac, text in self?.trace("L", mac, text) }
        central = CBCentralManager(delegate: self, queue: queue)
        lights = LightLinks(queue: queue, central: { [unowned self] in central }, now: { ProcessInfo.processInfo.systemUptime },
                            toFleet: { [weak self] work in self?.toFleet(work) })
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: Engine.tickEvery)
        t.setEventHandler { [weak self] in
            self?.engine.tick()
            self?.lights.tick()
        }
        t.resume()
        timer = t
    }

    private func now() -> Double { ProcessInfo.processInfo.systemUptime }

    private func toFleet(_ work: @escaping (Fleet) -> Void) {
        DispatchQueue.main.async { [weak fleet] in if let fleet { work(fleet) } }
    }

    private func trace(_ kind: String, _ mac: String, _ text: String) {
        tracer?.line("\(kind) \((names[mac] ?? mac).replacingOccurrences(of: " ", with: "")) \(text)")
    }

    // MARK: Transport, passed on to the engine

    func setDiscovery(_ on: Bool) { queue.async { [self] in engine.setDiscovery(on) } }
    func send(_ command: Command) { queue.async { [self] in engine.send(command) } }
    func join(mac: String, network: NetworkID, node: Int) { queue.async { [self] in engine.join(mac: mac, network: network, node: node) } }
    func setSolo(_ mac: String?) { queue.async { [self] in engine.setSolo(mac) } }
    func prepareLink(_ mac: String) { queue.async { [self] in engine.prepareLink(mac) } }
    func readBoxes(for seconds: Double) { queue.async { [self] in engine.readBoxes(for: seconds) } }
    func setAudio(_ mac: String?) { queue.async { [self] in engine.setAudio(mac) } }
    func setLight(_ id: String, to state: LightState) { queue.async { [self] in lights.set(id, to: state) } }
    func close(then done: @escaping () -> Void) { queue.async { [self] in engine.close(then: done) } }

    func update(network: NetworkID?, devices: [DeviceRecord]) {
        queue.async { [self] in
            names = Dictionary(devices.map { ($0.mac, $0.name) }) { a, _ in a }
            findKnown()
            engine.update(network: network, devices: devices)
            lights.update(devices)
        }
    }

    /// Added units the Mac has met before, without waiting for an advert.
    private func findKnown() {
        guard central.state == .poweredOn else { return }
        let ids = known.filter { names[$0.key] != nil && peripherals[$0.key] == nil }.compactMapValues(UUID.init)
        let found = Dictionary(central.retrievePeripherals(withIdentifiers: Array(ids.values)).map { ($0.identifier, $0) }) { a, _ in a }
        for (mac, id) in ids { if let p = found[id] { keep(p, mac) } }
    }

    private func keep(_ p: CBPeripheral, _ mac: String) {
        peripherals[mac] = p
        macs[p.identifier] = mac
        if names[mac] != nil, known[mac] != p.identifier.uuidString {
            known[mac] = p.identifier.uuidString
            UserDefaults.standard.set(known, forKey: "peripherals")
        }
    }
}

// MARK: - What the engine asks

extension Radio: Wire {
    var isOn: Bool { central.state == .poweredOn }
    var otherLinks: Int { lights.linkCount }
    var otherMissing: Bool { lights.anyMissing }
    func canConnect(_ mac: String) -> Bool { peripherals[mac] != nil }

    func connect(_ mac: String, listen: Bool) {
        guard let p = peripherals[mac] else { return }
        if listen { listening.insert(mac) } else { listening.remove(mac) }
        p.delegate = self
        central.connect(p)
    }

    func disconnect(_ mac: String) {
        guard let p = peripherals[mac] else { return }
        central.cancelPeripheralConnection(p)
    }

    /// A write without response sent when the system's queue is full is dropped with no error (Apple's
    /// documentation), so it waits instead. The flag has been reported stuck at false; after a second
    /// of that, send anyway. Nor does it go out until the link takes packets that long.
    func ready(_ mac: String, for packet: Vega.Packet) -> Bool {
        guard let p = peripherals[mac], p.maximumWriteValueLength(for: .withoutResponse) >= packet.data.count else { return false }
        if p.canSendWriteWithoutResponse {
            notReadySince[mac] = nil
            return true
        }
        guard let since = notReadySince[mac] else {
            notReadySince[mac] = now()
            return false
        }
        return now() - since > 1
    }

    func write(_ packet: Vega.Packet, to mac: String) {
        let uuid = packet.isBig ? Self.bigPacket : Self.deityWrite
        guard let p = peripherals[mac], let ch = chars[mac]?[uuid] else { return }
        p.writeValue(packet.data, for: ch, type: .withoutResponse)
        trace("W", mac, "\(uuid.uuidString) \([UInt8](packet.data).hex)")
    }

    func scan(_ on: Bool) {
        if on {
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        } else {
            central.stopScan()
        }
    }
}

// MARK: - What CoreBluetooth reports

extension Radio: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        let text = switch c.state {
        case .poweredOn: "Bluetooth on"
        case .poweredOff: "Bluetooth is off"
        case .unauthorized: "Bluetooth not allowed: System Settings › Privacy & Security › Bluetooth"
        case .unsupported: "This machine has no Bluetooth LE"
        case .resetting: "Bluetooth is resetting"
        default: "Bluetooth starting"
        }
        let problem: BluetoothProblem? = switch c.state {
        case .poweredOff: .off
        case .unauthorized: .unauthorized
        case .unsupported: .unsupported
        default: nil
        }
        toFleet {
            $0.bluetooth = text
            $0.bluetoothProblem = problem
            $0.log.info(text)
        }
        if c.state == .poweredOn {
            findKnown()
            engine.bluetoothOn()
            lights.connectKnown()
        } else {
            engine.bluetoothOff(text)
            lights.bluetoothDown(text)
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        let t = now()
        let name = ad[CBAdvertisementDataLocalNameKey] as? String ?? p.name ?? ""
        let mfg = (ad[CBAdvertisementDataManufacturerDataKey] as? Data).map { [UInt8]($0) }
        let found: Discovered
        if let mfg, let a = DeityAdvert(mfg) {
            keep(p, a.mac)
            engine.advertised(a)
            found = Discovered(id: a.mac, kind: a.product.kind, name: a.name, advert: a, rssi: rssi.intValue, seenAt: t)
        } else if NeewerAdvert.isLight(name: name) {
            lights.advertised(p)
            found = Discovered(id: p.identifier.uuidString, kind: .light, name: name, advert: nil, rssi: rssi.intValue, seenAt: t)
        } else {
            return
        }
        if let last = lastAdvertPost[found.id], t - last < 1 { return }
        lastAdvertPost[found.id] = t
        if let a = found.advert, let mfg { tracer?.line("V \(a.mac.suffix(4)) node=\(a.node) rssi=\(rssi.intValue) \(mfg.hex)") }
        toFleet { $0.advert(found) }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        if lights.owns(p) {
            p.delegate = self
            lights.didConnect(p)
            return
        }
        guard let mac = macs[p.identifier] else { c.cancelPeripheralConnection(p); return }
        chars[mac] = [:]
        trace("L", mac, "connected")
        engine.connected(mac)
        if p.state == .connected { p.discoverServices(Self.services) }
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        if lights.owns(p) { lights.didDisconnect(p, error: error); return }
        guard let mac = macs[p.identifier] else { return }
        chars[mac] = nil
        trace("L", mac, "disconnected\(error.map { ": " + $0.localizedDescription } ?? "")")
        engine.disconnected(mac, why: error?.localizedDescription)
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        if lights.owns(p) { lights.didFailToConnect(p, error: error); return }
        guard let mac = macs[p.identifier] else { return }
        trace("L", mac, "connect failed\(error.map { ": " + $0.localizedDescription } ?? "")")
        queue.asyncAfter(deadline: .now() + 2) { [self] in engine.connectFailed(mac, why: error?.localizedDescription) }
    }
}

extension Radio: CBPeripheralDelegate {
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        if lights.owns(p) { lights.didDiscoverServices(p); return }
        for s in p.services ?? [] { p.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        if lights.owns(p) { lights.didDiscoverCharacteristics(p, s); return }
        guard let mac = macs[p.identifier] else { return }
        for ch in s.characteristics ?? [] {
            chars[mac, default: [:]][ch.uuid] = ch
            if listening.contains(mac), ch.uuid == Self.deityNotify || ch.uuid == Self.bigPacket { p.setNotifyValue(true, for: ch) }
            if ch.uuid == Self.deityWrite { engine.writable(mac) }
        }
    }

    func peripheral(_ p: CBPeripheral, didReadRSSI rssi: NSNumber, error: Error?) {
        if lights.owns(p) { lights.didReadRSSI(p, rssi, error: error) }
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
        guard !lights.owns(p), let mac = macs[p.identifier] else { return }
        if ch.isNotifying { engine.hears(mac, big: ch.uuid == Self.bigPacket) }
        if let error { toFleet { $0.note(mac, .warning, "Couldn't subscribe to \(ch.uuid): \(error.localizedDescription)") } }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard let value = ch.value else { return }
        let bytes = [UInt8](value)
        if lights.owns(p) { lights.didUpdateValue(p, bytes); return }
        guard let mac = macs[p.identifier] else { return }
        if tracer != nil {
            if bytes.count >= 170, bytes[0] == 0x88, bytes[1] == 0x88 {
                trace("A", mac, "seq=\(Int(bytes[4]) << 8 | Int(bytes[5])) \(bytes.hex)")
            } else {
                trace("R", mac, "\(ch.uuid.uuidString) \(bytes.hex)")
            }
        }
        engine.received(bytes, from: mac)
    }
}
