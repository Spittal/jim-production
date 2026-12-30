import Foundation

/// Units being put on our network, by MAC, until they advertise on it. One at a time connects and is
/// sent the config; the rest wait their turn. (Ten joins started together on 18 Dec 2026 took over 20 s
/// each to connect, outlasted the old single 30 s limit, and three were left with nothing sent.)
struct Joins {
    struct Join {
        let network: NetworkID
        let node: Int
        let askedAt: Double
        /// When its connection was started; nil while it waits its turn.
        var connectAt: Double?
        /// When the network config was written.
        var sentAt: Double?
        var closed = false
    }

    /// Seconds allowed for each stage: connecting and sending, then advertising on our network.
    static let stage = 30.0
    /// The config needs this long to go out before the link is closed, which restarts its adverts.
    static let holdAfterSending = 1.0

    private(set) var all: [String: Join] = [:]

    subscript(mac: String) -> Join? { all[mac] }
    var isEmpty: Bool { all.isEmpty }
    var connecting: Bool { all.values.contains { $0.connectAt != nil && $0.sentAt == nil } }

    mutating func add(_ mac: String, _ j: Join) { all[mac] = j }
    mutating func remove(_ mac: String) { all[mac] = nil }
    mutating func connecting(_ mac: String, at t: Double) { all[mac]?.connectAt = t }
    mutating func sent(_ mac: String, at t: Double) { all[mac]?.sentAt = t }

    /// Joins that outlasted their stage, taken out, with why.
    mutating func expired(at t: Double) -> [(mac: String, why: String)] {
        var out: [(String, String)] = []
        for (mac, j) in all {
            if let sent = j.sentAt, t - sent > Self.stage {
                out.append((mac, "Still not on network \(j.network) \(Int(Self.stage)) s after being sent node \(j.node). Try Join again from its page."))
            } else if j.sentAt == nil, let started = j.connectAt, t - started > Self.stage {
                out.append((mac, "Couldn't connect to send the network config within \(Int(Self.stage)) s. Nothing was sent. Try Join again from its page."))
            }
        }
        for (mac, _) in out { all[mac] = nil }
        return out
    }

    /// Units whose config has had time to go out, once each.
    mutating func toClose(at t: Double) -> [String] {
        let macs = all.filter { !$0.value.closed && $0.value.sentAt.map { t - $0 >= Self.holdAfterSending } ?? false }.map(\.key)
        for mac in macs { all[mac]?.closed = true }
        return macs
    }

    /// The next to connect, if none is connecting.
    var next: String? {
        connecting ? nil : all.filter { $0.value.connectAt == nil }.min { $0.value.askedAt < $1.value.askedAt }?.key
    }
}
