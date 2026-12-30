import Foundation
import SwiftUI

/// `JimProduction --check <repo>`: frames against hardware-confirmed bytes, the decoder against the
/// fixture, and the health verdict replayed over real capture logs. Exits non-zero on any failure.
/// `--timeline <log>` prints a replay's verdicts once a second, for writing new checks.
enum SelfCheck {
    @MainActor
    static func runIfRequested() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--timeline"), i + 1 < args.count { exit(timeline(args[i + 1])) }
        if let i = args.firstIndex(of: "--snapshot"), i + 3 < args.count, let t = Double(args[i + 2]) {
            exit(snapshot(args[i + 1], at: t, to: args[i + 3]))
        }
        guard let i = args.firstIndex(of: "--check") else { return }
        exit(run(repo: i + 1 < args.count ? args[i + 1] : FileManager.default.currentDirectoryPath))
    }

    private static var failures = 0

    private static func expect(_ ok: Bool, _ what: String) {
        print(ok ? "ok   " : "FAIL ", what)
        if !ok { failures += 1 }
    }

    static func run(repo: String) -> Int32 {
        let logs = repo + "/research/tools/"
        frames()
        decoder(repo + "/JimProductionTests/Fixtures/")
        // Captures stay out of the repository, so a fresh clone hasn't got them.
        var skipped = 0
        for (log, check) in [("fail1.log", cardPullAndBatteryPull), ("demo1.log", streaming)] {
            if FileManager.default.fileExists(atPath: logs + log) {
                check(logs + log)
            } else {
                print("SKIPPED  replay of \(log): not on this machine (research/tools/)")
                skipped += 1
            }
        }
        print(failures > 0 ? "\(failures) failed" : skipped > 0 ? "checks passed, \(skipped) replays SKIPPED" : "all checks passed")
        return failures == 0 ? 0 : 1
    }

    // MARK: Frames: bytes the hardware accepted

    private static func frames() {
        let net = NetworkID(hex: "5ADB74")!
        expect(Vega.identify(net).hex == "A0065ADB744F", "identify frame")
        expect(Vega.read(.all, net: net, nodes: [1]).hex == "A31B5ADB740000017CFFFF00000000000000000000000000007A5C", "poll frame")
        expect(Vega.record(true, net: net, nodes: [1]).hex == "A31B5ADB74000001CC010000000000000000000000400000000D82", "record start frame")
        expect(Vega.configure(net, macTail: [0xD0, 0x0C, 0x74], node: 4).hex == "A10A5ADB74D00C7404A8", "network config frame (session 10)")
        var ten = Timecode()
        ten.hours = 10
        expect(Vega.setTimecode(ten, net: net, nodes: [7]).hex == "A31B5ADB74000040D40C000000150000000000000000000000F591", "set timecode frame (tc4.log)")
        let bits: [UInt8] = [0x11, 0x05, 0x26, 0x00]
        expect(Vega.syncAll(real: false, userBits: bits, net: net, nodes: Array(1...7)).hex
               == "A31B5ADB7400007FD4180800100100000000000011052600004168", "sync all ready frame (sync2.log)")
        expect(Vega.syncAll(real: true, userBits: bits, net: net, nodes: Array(1...7)).hex
               == "A31B5ADB7400007FD418080030010000000000001105260000 61A8".replacingOccurrences(of: " ", with: ""), "sync all real frame (sync2.log)")
        let logged = [UInt8](hex: "0000000000800 63FC57E00000000".replacingOccurrences(of: " ", with: ""))!
        if let c = DeviceClock(general: logged) {
            expect(Vega.setClock(c, net: net, nodes: [7]).hex == "A31B5ADB74000040BC08000000000000800 63FC57E00000000CC3F".replacingOccurrences(of: " ", with: ""),
                   "set clock frame round-trips (set1.log, \(c.text))")
        } else {
            expect(false, "set1.log clock decodes")
        }
        expect(Vega.audio(true)[184] == 0xAD && Vega.bigLiveRead[184] == 0x26, "big-packet checksums")
        expect(Neewer.power(true).hex == "788101 01FB".replacingOccurrences(of: " ", with: "") && Neewer.power(false).hex == "78810102FC",
               "Neewer power frames (published, not yet tried on our lights)")
        expect(Neewer.white(brightness: 50, kelvin: 5600, model: .rgb660Pro).hex == "788702 32386B".replacingOccurrences(of: " ", with: ""),
               "Neewer white frame, 660 PRO form")
    }

    // MARK: Decoder

    private static func decoder(_ fixtures: String) {
        guard let text = try? String(contentsOfFile: fixtures + "monitor-blocks.txt", encoding: .utf8),
              let expected = FileManager.default.contents(atPath: fixtures + "monitor-expected.pcm") else {
            expect(false, "decoder fixtures in \(fixtures)")
            return
        }
        let want = expected.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        let d = MonitorDecoder()
        var worst = 0
        for (i, line) in text.split(separator: "\n").enumerated() {
            let pcm = d.decode([UInt8](hex: String(line))![...])
            for j in 0..<320 { worst = max(worst, abs(Int(pcm[j]) - Int(want[i * 320 + j]))) }
        }
        expect(worst == 0, "AudioToolbox IMA decode matches the reference decoder on 50 blocks (worst diff \(worst))")
    }

    // MARK: Replays

    private static func load(_ path: String) -> Replay? {
        guard let log = try? CaptureLog(path: path) else {
            expect(false, "read \(path)")
            return nil
        }
        return Replay(log)
    }

    /// fail1.log (session 11, findings 89-97): MIC 14 polled once a second through MIC 13. Our start
    /// at 4.1 s; card pulled about 42 s (status stays REC with error 0; elapsed freezes, then reads
    /// 0/0, then jumps back to the old value at 46.3 s); STOP at 48.1 s; the unit restarts by itself
    /// at 67.3 s; stopped from its button at 80.5 s; battery pulled, last reply 95.5 s.
    private static func cardPullAndBatteryPull(_ path: String) {
        guard let replay = load(path), let mic = replay.fleet.recorders.first(where: { $0.name == "MIC 14" }) else {
            expect(false, "fail1.log has MIC 14")
            return
        }
        var verdicts: [(Double, Health.Verdict)] = []
        replay.advance(to: replay.duration + 12) { t in
            let v = mic.health(now: t).verdict
            if verdicts.last?.1 != v { verdicts.append((t, v)) }
        }
        func first(_ match: (Health.Verdict) -> Bool) -> Double? { verdicts.first { match($0.1) }?.0 }
        let rec = first { $0 == .recording }
        let stalled = first { if case .stalled = $0 { true } else { false } }
        let lost = first { if case .lost = $0 { true } else { false } }
        let verifiedDuringPull = verdicts.contains { (42...48.1).contains($0.0) && $0.1 == .recording }
        for (t, v) in verdicts { print(String(format: "      %6.1f  %@", t, "\(v)")) }
        expect(rec.map { (4...7).contains($0) } ?? false, "fail1: recording verified at take start (\(rec.map { String(format: "%.1f", $0) } ?? "never"))")
        expect(stalled.map { (42...45).contains($0) } ?? false, "fail1: card pull caught as REC not verified (\(stalled.map { String(format: "%.1f", $0) } ?? "never"))")
        expect(lost.map { (95...97).contains($0 - Health.lostAfter(recording: false)) } ?? false, "fail1: battery pull caught as lost (\(lost.map { String(format: "%.1f", $0) } ?? "never"))")
        expect(!verifiedDuringPull, "fail1: never shown as recording while the card was out or loading")
        let uncommanded = mic.log.entries.filter { $0.level == .alarm && $0.text.contains("not from this app") }.count
        expect(uncommanded >= 2, "fail1: starts and stops made on the unit raise alarms (\(uncommanded))")
    }

    /// demo1.log (session 15): six recorders on direct links, streaming, big-packet status every second.
    private static func streaming(_ path: String) {
        guard let replay = load(path) else { return }
        replay.advance(to: replay.duration)
        let mics = replay.fleet.recorders
        expect(mics.count == 6, "demo1: six recorders (\(mics.map(\.name).joined(separator: ", ")))")
        for m in mics {
            print("      \(m.name): \(m.packets) packets, \(m.lostPackets) lost, battery \(m.batteryBars.map(String.init) ?? "?"), status \(m.status?.state.label ?? "none")")
        }
        expect(mics.allSatisfy { $0.frameRate?.name == "24" }, "demo1: every recorder reports 24 fps (rate index 1)")
        replay.fleet.setTimecodeReference(mics.first?.id)
        let sync = mics.map { replay.fleet.sync($0.id) }
        print("      sync (frames vs \(mics.first?.name ?? "none")):", sync.map { $0.map { String(format: "%+.1f", $0.frames) } ?? "?" })
        expect(sync.allSatisfy { $0?.withinTolerance ?? false },
               "demo1: units synced in session 9 read within the live tolerance (\(syncTolerance) s)")
        expect(mics.allSatisfy { $0.packets > 500 }, "demo1: every recorder streamed audio")
        expect(mics.allSatisfy { $0.batteryBars != nil && $0.status != nil }, "demo1: every recorder has battery and status")
    }

    /// `--snapshot <log> <seconds> <out.png>`: the card grid as it would look at that point of a
    /// replay, rendered offscreen in dark mode. Offscreen rendering leaves out the window, toolbar,
    /// glass and forms; run `scripts/run.sh --replay` to see those.
    @MainActor
    private static func snapshot(_ path: String, at t: Double, to out: String) -> Int32 {
        guard let replay = load(path) else { return 1 }
        // With --fake-lights: the mock rig, three lights showing colour, an effect and tint.
        if CommandLine.arguments.contains("--fake-lights") {
            let f = replay.fleet
            f.addFakeLights()
            f.set(f.lights[1], to: LightState(on: true, brightness: 60, colour: .colour(hue: 210, saturation: 90)))
            f.set(f.lights[2], to: LightState(on: true, brightness: 45, colour: .effect(.candle)))
            f.set(f.lights[7], to: .white(70, 5600, gm: 8))
        }
        replay.advance(to: t) { _ in replay.fleet.mockLights?.tick() }
        replay.fleet.replayText = "Replay of \(URL(fileURLWithPath: path).lastPathComponent) at \(Int(t)) s"
        // With --open <name>: that microphone's or timecode box's page instead of the grid.
        // --height and --width <points> for the size.
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let open = value("--open")
        // --reference <name>: with that unit as the timecode reference.
        if let name = value("--reference") { replay.fleet.setTimecodeReference(replay.fleet.units.first { $0.name == name }?.id) }
        let page = replay.fleet.recorders.first { $0.name == open }, box = replay.fleet.timecodes.first { $0.name == open }
        let light = replay.fleet.lights.first { $0.name == open }
        let size = CGSize(width: value("--width").flatMap { Double($0) } ?? 1280, height: value("--height").flatMap { Double($0) } ?? (args.contains("--fake-lights") ? 1500 : 1100))
        let view = Group {
            if let page {
                RecorderDetail(recorder: page)
            } else if let box {
                TimecodeDetail(box: box)
            } else if let light {
                LightDetail(light: light)
            } else {
                VStack(spacing: 0) {
                    DeviceGrid(removing: .constant(nil))
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(replay.fleet)
        // A real window, never shown: ImageRenderer can't draw views with AppKit parts (drag and drop).
        NSApplication.shared.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: view)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            print("render failed")
            return 1
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return 1 }
        do { try png.write(to: URL(fileURLWithPath: out)) } catch { print("render failed: \(error)"); return 1 }
        return 0
    }

    private static func timeline(_ path: String) -> Int32 {
        guard let replay = load(path) else { return 1 }
        print("devices:", replay.fleet.library.devices.map { "\($0.name) \($0.kind) node \($0.node ?? 0) \($0.mac)" })
        var next = 0.0
        replay.advance(to: replay.duration + 12) { t in
            guard t >= next else { return }
            next = t + 1
            let parts = replay.fleet.recorders.map { r -> String in
                let h = r.health(now: t)
                return "\(r.name): \(h.verdict) el=\(r.status?.elapsed ?? -1) rem=\(r.status?.remaining ?? -1) \(h.warnings)"
            }
            print(String(format: "%6.1f ", t) + parts.joined(separator: " | "))
        }
        for r in replay.fleet.recorders { for e in r.log.entries { print(r.name, e.level, e.text) } }
        return 0
    }
}

extension Data {
    var hex: String { [UInt8](self).hex }
}
