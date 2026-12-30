import Foundation

/// What the engine needs from Bluetooth, and all it knows of it. `Radio` is the real one
/// (CoreBluetooth); the tests have a fake mesh that loses frames. Units are named by MAC.
protocol Wire: AnyObject {
    var isOn: Bool { get }
    /// Connections held or being made for things that aren't Deity units (the lights).
    var otherLinks: Int { get }
    /// One of those is missing, so scanning is wanted.
    var otherMissing: Bool { get }
    /// The Mac knows this unit well enough to connect without hearing its advert first.
    func canConnect(_ mac: String) -> Bool
    /// `listen`: subscribe to what the unit sends. A join only writes, so it doesn't.
    func connect(_ mac: String, listen: Bool)
    func disconnect(_ mac: String)
    /// Whether a write will go out now rather than be dropped.
    func ready(_ mac: String, for packet: Vega.Packet) -> Bool
    func write(_ packet: Vega.Packet, to mac: String)
    func scan(_ on: Bool)
}

/// What the engine reports. The radio delivers these on the main thread, in order.
protocol EngineListener: AnyObject {
    /// Everything a link brought, before anything is concluded from it.
    func ingest(link: String, _ bytes: [UInt8], at t: Double)
    func linkChanged(_ mac: String, _ phase: LinkPhase, note: String?)
    /// A line for a unit's log, or the app's when `mac` is nil.
    func note(_ mac: String?, _ level: LogEntry.Level, _ text: String)
    /// Something the operator must see now.
    func raise(_ mac: String, _ text: String)
    /// The unit asked for with `setSolo` is the only one linked.
    func soloReady(_ mac: String)
}
