import SwiftUI
import Testing
@testable import JimProduction

/// The card is a link to the microphone's page. The row for its last audio check, inside it,
/// must open and close in place without following the link.
@MainActor @Suite struct CardClicks {
    @Observable final class Path { var routes: [Route] = [] }

    private struct Card: View {
        @Bindable var path: Path
        let fleet: Fleet
        @State private var height = 0.0
        let measured: (Double) -> Void

        var body: some View {
            NavigationStack(path: $path.routes) {
                VStack(spacing: 0) {
                    NavigationLink(value: Route.recorder(fleet.recorders[0].id)) { RecorderCard(recorder: fleet.recorders[0]) }
                        .buttonStyle(.plain)
                        .onGeometryChange(for: Double.self) { $0.size.height } action: { measured($0) }
                    Spacer(minLength: 0)
                }
                .navigationDestination(for: Route.self) { _ in Text("page") }
            }
            .environment(fleet)
        }
    }

    private func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    @Test func theLastCheckOpensInPlace() async throws {
        let r = DeviceRecord(kind: .recorder, mac: "A4C138D00001", node: 1, name: "MIC 1")
        let fleet = Fleet(library: Library(network: NetworkID(hex: "5ADB74"), devices: [r]), libraryURL: nil, logDirectory: nil, clock: { 0 })
        try fleet.recorders[0].checks.add(samples: [Float](repeating: 0.1, count: 16000), date: .now, signal: true, arrived: true, loudest: -20)
        let path = Path()
        var height = 0.0
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Card(path: path, fleet: fleet) { height = $0 })
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        await wait(0.5)
        let closed = height
        #expect(closed > 100)

        /// A click `up` points above the card's bottom edge.
        func click(up: Double) async {
            let top = host.safeAreaInsets.top
            let p = CGPoint(x: 60, y: host.bounds.height - top - height + up)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                await wait(0.05)
            }
            await wait(0.6)
        }
        await click(up: 18)
        #expect(height > closed + 40, "the row opened (\(closed) to \(height))")
        #expect(path.routes.isEmpty, "the page did not open")
        // The rest of the card is still the link.
        await click(up: height - 30)
        #expect(path.routes == [.recorder(r.mac)])
    }
}
