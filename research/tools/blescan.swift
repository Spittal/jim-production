// BLEProbe: research tool for the Mount Unpleasant production app.
//
//   scan <seconds> [all]
//       Passive scan. Logs Deity "Vega" adverts (manufacturer data F6 03 / 11 02) and Neewer lights.
//       "all" logs every advert.
//   multi <seconds> <mac,mac,...> [write=...]...
//       Like gatt, but connects to every listed device (matched by MAC in the advert) at once and
//       sends the same writes to each. Received lines are tagged RX[<last 4 of MAC>].
//   gatt <match> <seconds> [write=<charUUID>:<hex>[@delayMs]]...
//       Connects to the first device whose name or manufacturer-data hex contains <match>
//       (case-insensitive, spaces ignored), dumps the GATT table, subscribes to every
//       notify/indicate characteristic and logs everything received. Optional writes are sent
//       (without response when supported) after subscription.
//
// The first 600 s are spent waiting for Bluetooth permission if it has not been granted yet.
import CoreBluetooth
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let t0 = Date()
func log(_ s: String) { print(String(format: "%8.3f ", Date().timeIntervalSince(t0)) + s) }
func hex(_ d: Data?) -> String { d?.map { String(format: "%02X", $0) }.joined(separator: " ") ?? "" }
func unhex(_ s: String) -> Data {
    let c = Array(s.replacingOccurrences(of: " ", with: ""))
    var d = Data(); var i = 0
    while i + 1 < c.count { d.append(UInt8(String(c[i...i+1]), radix: 16) ?? 0); i += 2 }
    return d
}

let args = Array(CommandLine.arguments.dropFirst())
let mode = args.first ?? "scan"

final class Probe: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var central: CBCentralManager!
    var target: CBPeripheral?
    var targets: [UUID: CBPeripheral] = [:]
    var wanted: [String] = []
    var tag: [UUID: String] = [:]
    var charsBy: [UUID: [CBUUID: CBCharacteristic]] = [:]
    var writeTemplate: [(CBUUID, Data, Int)] = []
    var counts: [String: Int] = [:]
    var pendingWrites: [(CBUUID, Data, Int)] = []
    var chars: [CBUUID: CBCharacteristic] = [:]
    var started = false

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
        if mode == "multi", args.count > 2 { wanted = args[2].uppercased().split(separator: ",").map(String.init) }
        for a in args where a.hasPrefix("write=") {
            let body = a.dropFirst(6)
            let parts = body.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let hd = parts[1].split(separator: "@").map(String.init)
            pendingWrites.append((CBUUID(string: parts[0]), unhex(hd[0]), hd.count > 1 ? Int(hd[1]) ?? 300 : 300))
        }
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        log("state=\(c.state.rawValue) auth=\(CBCentralManager.authorization.rawValue)")
        guard c.state == .poweredOn, !started else { return }
        started = true
        let secs = Double(mode == "gatt" ? (args.count > 2 ? args[2] : "20") : (args.count > 1 ? args[1] : "20")) ?? 20
        writeTemplate = pendingWrites
        DispatchQueue.main.asyncAfter(deadline: .now() + secs) {
            log("done counts=\(self.counts)")
            if let t = self.target { c.cancelPeripheralConnection(t) }
            for t in self.targets.values { c.cancelPeripheralConnection(t) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
        }
        c.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        let mfg = ad[CBAdvertisementDataManufacturerDataKey] as? Data
        let name = (ad[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        let h = hex(mfg)
        let vega = h.hasPrefix("F6 03") || h.hasPrefix("11 02")
        let neewer = name.uppercased().contains("NEEWER") || name.uppercased().hasPrefix("NW-")
        if mode == "multi" {
            let hay = h.replacingOccurrences(of: " ", with: "")
            guard let w = wanted.first(where: { hay.contains($0) }), targets[p.identifier] == nil else { return }
            wanted.removeAll { $0 == w }
            log("MATCH \(w) rssi=\(rssi) name='\(name)'")
            targets[p.identifier] = p; tag[p.identifier] = String(w.suffix(4)); p.delegate = self
            c.connect(p)
            if wanted.isEmpty { c.stopScan() }
            return
        }
        if mode == "gatt" {
            guard target == nil, args.count > 1 else { return }
            let m = args[1].uppercased().replacingOccurrences(of: " ", with: "")
            let hay = name.uppercased() + "|" + h.replacingOccurrences(of: " ", with: "")
            guard hay.contains(m) else { return }
            log("MATCH \(p.identifier) rssi=\(rssi) name='\(name)' mfg=\(h)")
            target = p; p.delegate = self
            c.stopScan(); c.connect(p)
            return
        }
        guard args.contains("all") || vega || neewer else { return }
        let svc = (ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map(\.uuidString).joined(separator: ",") ?? ""
        let conn = (ad[CBAdvertisementDataIsConnectable] as? NSNumber)?.intValue ?? -1
        counts[String(p.identifier.uuidString.prefix(8)), default: 0] += 1
        log("\(p.identifier.uuidString.prefix(8)) rssi=\(rssi) conn=\(conn) name='\(name)' svc=[\(svc)] mfg=\(h)")
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        log("CONNECTED \(tag[p.identifier] ?? "") mtu(withoutResponse)=\(p.maximumWriteValueLength(for: .withoutResponse)) mtu(withResponse)=\(p.maximumWriteValueLength(for: .withResponse))")
        p.discoverServices(nil)
    }
    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) { log("FAILED CONNECT \(String(describing: error))") }
    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) { log("DISCONNECTED \(String(describing: error))") }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        for s in p.services ?? [] { log("SERVICE \(s.uuid.uuidString)"); p.discoverCharacteristics(nil, for: s) }
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for ch in s.characteristics ?? [] {
            var props: [String] = []
            if ch.properties.contains(.read) { props.append("read") }
            if ch.properties.contains(.write) { props.append("write") }
            if ch.properties.contains(.writeWithoutResponse) { props.append("writeNR") }
            if ch.properties.contains(.notify) { props.append("notify") }
            if ch.properties.contains(.indicate) { props.append("indicate") }
            log("  CHAR \(s.uuid.uuidString)/\(ch.uuid.uuidString) [\(props.joined(separator: ","))]")
            chars[ch.uuid] = ch
            charsBy[p.identifier, default: [:]][ch.uuid] = ch
            if ch.properties.contains(.read) { p.readValue(for: ch) }
            if ch.properties.contains(.notify) || ch.properties.contains(.indicate) { p.setNotifyValue(true, for: ch) }
        }
        let myWrites = mode == "multi" ? writeTemplate : pendingWrites
        if !myWrites.isEmpty, s.uuid == (p.services ?? []).last?.uuid {
            var delay = 1000
            let pid = p.identifier
            for (u, d, gap) in myWrites {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) {
                    guard let ch = (mode == "multi" ? self.charsBy[pid]?[u] : self.chars[u]) else { log("WRITE no char \(u)"); return }
                    let type: CBCharacteristicWriteType = ch.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
                    log("WRITE \(self.tag[pid] ?? "") \(u.uuidString) type=\(type == .withoutResponse ? "NR" : "R") \(hex(d))")
                    p.writeValue(d, for: ch, type: type)
                }
                delay += gap
            }
            pendingWrites = []
        }
    }
    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
        log("  NOTIFY \(ch.uuid.uuidString) on=\(ch.isNotifying) err=\(String(describing: error))")
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        counts[ch.uuid.uuidString, default: 0] += 1
        if mode == "multi" { counts[(tag[p.identifier] ?? "?") + "/" + ch.uuid.uuidString, default: 0] += 1; log("RX[\(tag[p.identifier] ?? "?")] \(ch.uuid.uuidString) len=\(ch.value?.count ?? 0) \(hex(ch.value))"); return }
        log("RX \(ch.uuid.uuidString) len=\(ch.value?.count ?? 0) \(hex(ch.value))")
    }
    func peripheral(_ p: CBPeripheral, didWriteValueFor ch: CBCharacteristic, error: Error?) { log("WROTE \(ch.uuid.uuidString) err=\(String(describing: error))") }
}

print("launch mode=\(mode) auth=\(CBCentralManager.authorization.rawValue) (0=notDetermined 1=restricted 2=denied 3=allowed)")
let probe = Probe()
DispatchQueue.main.asyncAfter(deadline: .now() + 600) { if !probe.started { log("gave up waiting for Bluetooth permission"); exit(2) } }
RunLoop.main.run()
