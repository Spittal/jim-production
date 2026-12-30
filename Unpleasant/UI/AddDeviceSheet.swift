import SwiftUI

/// Units of one kind seen advertising, with what can be done about each.
struct AddDeviceSheet: View {
    let kind: DeviceKind
    @Environment(Fleet.self) private var fleet
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                List {
                    let seen = fleet.discovered.values.filter { $0.kind == kind && !fleet.isAdded($0.id) && fleet.now() - $0.seenAt < 30 }
                        .sorted { $0.name < $1.name }
                    if kind == .light {
                        Section("Seen nearby") { ForEach(seen) { row($0) } }
                    } else {
                        Section {
                            ForEach(seen.filter { place($0) == .ours }) { row($0) }
                        } header: {
                            Text(fleet.library.network.map { "On network \($0.description)" } ?? "On a network (the first one added sets ours)")
                        }
                        Section("Not on a network") {
                            ForEach(seen.filter { place($0) == .none }) { row($0) }
                        }
                        Section {
                            ForEach(seen.filter { place($0) == .other }) { row($0) }
                        } header: {
                            Text("On another network")
                        } footer: {
                            Text("To move one of these to ours, reset Bluetooth on the unit first; it then shows under Not on a network.")
                        }
                    }
                }
            }
            .navigationTitle("Add \(kind == .recorder ? "Microphone" : kind == .timecode ? "Timecode Box" : "Light")")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                Text("Units linked to another app (Sidus Audio) don't advertise and won't appear here.")
                    .font(Theme.labelFont).foregroundStyle(Theme.textDim).padding(8)
            }
        }
        .frame(minWidth: 460, minHeight: 380)
    }

    /// Which network a Deity unit advertises: ours (or any, before the first unit sets ours), none
    /// (never set up, or reset), or someone else's.
    private enum Place { case ours, none, other }

    private func place(_ d: Discovered) -> Place {
        guard let a = d.advert, !a.isUnconfigured else { return .none }
        return fleet.library.network == nil || a.network == fleet.library.network ? .ours : .other
    }

    private func row(_ d: Discovered) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(d.name).font(Theme.valueFont)
                Text([d.advert.map { "\($0.product.rawValue)" }, d.kind == .light ? nil : d.id,
                      d.advert.flatMap { $0.isUnconfigured ? nil : "node \($0.node)" }, "\(d.rssi) dBm"]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.labelFont).foregroundStyle(Theme.textDim)
            }
            Spacer()
            if d.kind == .light {
                Button("Add") { fleet.add(d) }
            } else {
                switch place(d) {
                case .ours: Button("Add") { fleet.add(d) }
                // Also joins it to our network, on the lowest free node id.
                case .none: Button("Add") { fleet.add(d) }.disabled(fleet.library.network == nil || fleet.nextFreeNode() == nil)
                case .other: Text("Other network").font(Theme.labelFont).foregroundStyle(Theme.textDim)
                }
            }
        }
    }
}
