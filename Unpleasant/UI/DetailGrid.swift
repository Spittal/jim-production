import SwiftUI

/// A device's page, across the whole window (owner, 29 Dec 2026): what matters most along the top,
/// its sections in as many columns as fit, its log along the bottom. Each column is a grouped form,
/// so rows and controls look as they do in System Settings.
struct DetailGrid<Header: View>: View {
    /// Groups of sections that stay together, most important first.
    let blocks: [AnyView]
    let log: DeviceLog
    @ViewBuilder let header: Header
    @State private var width = 1280.0

    private static var narrowest: Double { 390 }

    var body: some View {
        let count = max(1, min(blocks.count, Int((width - 24) / Self.narrowest)))
        ScrollView {
            VStack(spacing: 0) {
                header.padding(.horizontal, 20).padding(.top, 16)
                HStack(alignment: .top, spacing: -16) {
                    ForEach(0..<count, id: \.self) { c in
                        Form {
                            ForEach(blocks.indices.filter { column($0, of: count) == c }, id: \.self) { blocks[$0] }
                        }
                        .formStyle(.grouped)
                        .scrollDisabled(true)
                        .scrollContentBackground(.hidden)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
                LogPanel(log: log).padding(.horizontal, 20).padding(.bottom, 20)
            }
        }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }

    /// Two columns are filled in turn, to come out about level; otherwise the last takes what's left.
    private func column(_ block: Int, of count: Int) -> Int {
        count == 2 ? block % 2 : min(block, count - 1)
    }
}

extension View {
    /// The look of a grouped form's section, for what runs the width of the page.
    func panel() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quinary, in: Theme.cardShape)
    }
}
