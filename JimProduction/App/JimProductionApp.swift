import SwiftUI

@main
struct JimProductionApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif
    @State private var driver: Driver

    init() {
        SelfCheck.runIfRequested()
        _driver = State(initialValue: Driver.fromArguments())
    }

    var body: some Scene {
        #if os(macOS)
        Window("Jim Production", id: "main") {
            root.frame(minWidth: 700, minHeight: 500)
        }
        .defaultSize(width: 1280, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                AddActions(shortcuts: true).environment(driver.fleet)
            }
            // The same three lists as the toolbar's menus, with shortcuts.
            CommandMenu("Microphones") { MicrophoneActions(shortcuts: true).environment(driver.fleet) }
            CommandMenu("Lighting") { LightingActions(shortcuts: true).environment(driver.fleet) }
            CommandGroup(after: .sidebar) {
                Button("Show Logs in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([DeviceLog.directory])
                }
                .keyboardShortcut("l", modifiers: [.command, .option])
            }
        }
        #else
        WindowGroup { root }
        #endif
    }

    private var root: some View {
        ContentView()
            .environment(driver.fleet)
    }
}

#if os(macOS)
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    /// Quit closes the Bluetooth links cleanly first (`Transport.close`), which takes a second or two.
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard let close = Driver.beforeQuit else { return .terminateNow }
        close { app.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}
#endif

/// Feeds the fleet: the Bluetooth radio, or with `--replay <log> [--speed n]` a capture log at
/// real speed, no Bluetooth.
final class Driver {
    /// Closes the links before the app quits; set when there is a radio.
    static var beforeQuit: ((@escaping () -> Void) -> Void)?
    private var signals: [DispatchSourceSignal] = []

    let fleet: Fleet
    private var radio: Radio?
    private var replay: Replay?
    private var timer: Timer?
    private var mockTimer: Timer?
    private var measure: Measurement?
    /// Held while there is a radio: with its window covered or the display off, macOS would slow the app's
    /// timers (App Nap) or put the Mac to sleep, and alarms would come late or not at all.
    private var awake: NSObjectProtocol?

    private init(fleet: Fleet) { self.fleet = fleet }

    static func fromArguments() -> Driver {
        let d = make()
        if CommandLine.arguments.contains("--fake-lights") {
            d.fleet.addFakeLights()
            d.mockTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak fleet = d.fleet] _ in fleet?.mockLights?.tick() }
        }
        return d
    }

    private static func make() -> Driver {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--replay"), i + 1 < args.count {
            let log: CaptureLog
            do { log = try CaptureLog(path: args[i + 1]) } catch { fatalError("Can't read \(args[i + 1]): \(error)") }
            let speed = args.firstIndex(of: "--speed").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? 1
            let replay = Replay(log)
            let d = Driver(fleet: replay.fleet)
            d.replay = replay
            replay.fleet.replayText = "Replaying \(URL(fileURLWithPath: args[i + 1]).lastPathComponent)"
            d.timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
                replay.advance(to: replay.t + 0.05 * speed)
                if replay.finished, !(replay.fleet.replayText ?? "").hasPrefix("Replay finished") {
                    replay.fleet.replayText = "Replay finished at \(Int(replay.duration)) s"
                }
            }
            return d
        }
        let d = Driver(fleet: Fleet.live())
        // Hosted unit tests run inside the app: no Bluetooth for them.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return d }
        let radio = Radio(fleet: d.fleet)
        d.radio = radio
        d.awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Watching the microphones")
        d.fleet.transport = radio
        radio.update(network: d.fleet.library.network, devices: d.fleet.library.devices)
        Driver.beforeQuit = { [weak radio, weak fleet = d.fleet] done in
            fleet?.keepLiveAudio()
            fleet?.saveLightSettings()
            if let radio { radio.close(then: done) } else { done() }
        }
        // Ctrl-C or a kill from the terminal closes the links too, as Quit does.
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [fleet = d.fleet] in fleet.keepLiveAudio(); fleet.saveLightSettings(); radio.close { exit(0) } }
            source.resume()
            d.signals.append(source)
        }
        d.timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak fleet = d.fleet] _ in fleet?.tick() }
        if let i = CommandLine.arguments.firstIndex(of: "--measure"), i + 1 < CommandLine.arguments.count, let s = Double(CommandLine.arguments[i + 1]) {
            d.measure = Measurement(fleet: d.fleet, seconds: s)
        }
        return d
    }
}
