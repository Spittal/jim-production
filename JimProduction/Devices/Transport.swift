import Foundation

/// What the app asks of the units. The `Engine` does it; `Radio` passes it on to the engine on its own
/// queue; a replay has none. Everything asked of a Deity unit goes through `send`, as a `Command` made
/// by `PR2Service` or `TC1Service`, and ends in a `CommandResult` for each unit.
protocol Transport: AnyObject {
    /// The Add sheet is open: keep looking for units nobody has added yet.
    func setDiscovery(_ on: Bool)
    func update(network: NetworkID?, devices: [DeviceRecord])
    func send(_ command: Command)
    /// Writes our network id and `node` to a unit advertising as on no network (`A1`). Once it
    /// advertises on our network it links like any added unit.
    func join(mac: String, network: NetworkID, node: Int)
    /// Hold a link to this unit only, so a sync has one possible master. Its link is made first, then
    /// reads stop for a second and the others are let go. `Fleet.soloReady` says it is so. nil puts the
    /// mesh back.
    func setSolo(_ mac: String?)
    /// Link to this unit now, as a sync to it is about to be asked for.
    func prepareLink(_ mac: String)
    /// Timecode boxes are read once a minute; about once a second for this long.
    func readBoxes(for seconds: Double)
    /// Monitor audio from this recorder only (nil: none). It is given a link for it, which takes a few seconds.
    func setAudio(_ mac: String?)
    /// A light's output. Paced by the radio; the latest value wins.
    func setLight(_ id: String, to state: LightState)
    /// Before quitting: stop, close every link cleanly, then call `done` on the main queue.
    func close(then done: @escaping () -> Void)
}

extension Transport {
    func setDiscovery(_ on: Bool) {}
    func update(network: NetworkID?, devices: [DeviceRecord]) {}
    func send(_ command: Command) {}
    func join(mac: String, network: NetworkID, node: Int) {}
    func setSolo(_ mac: String?) {}
    func prepareLink(_ mac: String) {}
    func readBoxes(for seconds: Double) {}
    func setAudio(_ mac: String?) {}
    func setLight(_ id: String, to state: LightState) {}
    func close(then done: @escaping () -> Void) { done() }
}
