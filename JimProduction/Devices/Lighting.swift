import Foundation

/// The two Neewer models on the production (docs/research/02-neewer-lights.md).
enum LightModel: String, Codable {
    case rgb660Pro, cb120b

    var text: String {
        switch self {
        case .rgb660Pro: "660 PRO RGB"
        case .cb120b: "CB120B"
        }
    }

    var kelvin: ClosedRange<Int> {
        switch self {
        case .rgb660Pro: 3200...5600
        case .cb120b: 2700...6500
        }
    }

    /// Colour (HSI) and the built-in effects: the 660 PRO.
    var hasColour: Bool { self == .rgb660Pro }
    /// Green-magenta tint on white: the CB120B, whose white frame carries it.
    var hasTint: Bool { self == .cb120b }

    var kinds: [LightColour.Kind] { hasColour ? LightColour.Kind.allCases : [.white] }

    /// What a light shows before it's been set here.
    var startingState: LightState {
        LightState(on: false, brightness: 50, colour: .white(kelvin: kelvin.upperBound, gm: 0))
    }

    /// `s` brought into this model's ranges, or nil if the model can't show it at all.
    func fit(_ s: LightState) -> LightState? {
        var s = s
        s.brightness = min(max(s.brightness, 0), 100)
        switch s.colour {
        case .white(let k, let gm):
            s.colour = .white(kelvin: min(max(k, kelvin.lowerBound), kelvin.upperBound), gm: hasTint ? min(max(gm, -50), 50) : 0)
        case .colour(let h, let sat):
            guard hasColour else { return nil }
            s.colour = .colour(hue: (h % 360 + 360) % 360, saturation: min(max(sat, 0), 100))
        case .effect:
            guard hasColour else { return nil }
        }
        return s
    }
}

/// A light's output: power, brightness and what kind of light it gives.
struct LightState: Codable, Hashable {
    var on: Bool
    /// 0...100 %.
    var brightness: Int
    var colour: LightColour

    static func white(_ brightness: Int, _ kelvin: Int, gm: Int = 0) -> LightState {
        LightState(on: true, brightness: brightness, colour: .white(kelvin: kelvin, gm: gm))
    }

    var text: String { on ? "\(brightness)%, \(colour.text)" : "Off" }

    /// Part way from `self` to `to`. Power switches on at the start of a fade up and off at the
    /// end of a fade down, so a light never jumps to full while fading. Between two kinds of light
    /// (white to colour, or to or from an effect) the kind changes at the start and only the
    /// brightness fades.
    func blend(to: LightState, _ f: Double) -> LightState {
        // Exactly the target at the end, so a scene that turns a light off still matches it.
        guard f < 1 else { return to }
        let from = on ? self : LightState(on: false, brightness: 0, colour: to.colour)
        let target = to.on ? to : LightState(on: false, brightness: 0, colour: from.colour)
        return LightState(on: from.on || target.on,
                          brightness: lerp(from.brightness, target.brightness, f),
                          colour: from.colour.blend(to: target.colour, f))
    }
}

/// White, colour or a built-in effect (docs/protocol/05-neewer.md).
enum LightColour: Codable, Hashable {
    /// Colour temperature, and green-magenta tint -50...50 (0 neutral; the CB120B only).
    case white(kelvin: Int, gm: Int)
    /// Hue 0...359 degrees and saturation 0...100 %. The 660 PRO only.
    case colour(hue: Int, saturation: Int)
    /// One of the panel's own animations. The 660 PRO only.
    case effect(LightEffect)

    var kind: Kind {
        switch self {
        case .white: .white
        case .colour: .colour
        case .effect: .effect
        }
    }

    enum Kind: String, CaseIterable, Identifiable {
        case white = "White", colour = "Colour", effect = "Effect"
        var id: Self { self }
    }

    var text: String {
        switch self {
        case .white(let k, 0): "\(k) K"
        case .white(let k, let gm): "\(k) K, tint \(gm > 0 ? "+" : "")\(gm)"
        case .colour(let h, let s): "hue \(h)°, \(s)% saturation"
        case .effect(let e): e.name
        }
    }

    func blend(to: LightColour, _ f: Double) -> LightColour {
        switch (self, to) {
        case let (.white(k1, g1), .white(k2, g2)):
            return .white(kelvin: lerp(k1, k2, f), gm: lerp(g1, g2, f))
        case let (.colour(h1, s1), .colour(h2, s2)):
            // The short way round the colour wheel.
            let d = ((h2 - h1) % 360 + 540) % 360 - 180
            return .colour(hue: (lerp(h1, h1 + d, f) % 360 + 360) % 360, saturation: lerp(s1, s2, f))
        default:
            return to
        }
    }
}

/// The 660 PRO's nine built-in animations, sent as `78 88 02 brr fx`. The names and their order are
/// NeewerLite's list for nine-effect lights; which number is which is inferred from that order and
/// not yet seen on our lights.
enum LightEffect: Int, Codable, CaseIterable, Identifiable {
    case squadCar = 1, ambulance, fireEngine, fireworks, party, candle, lightning, paparazzi, tvScreen

    var id: Self { self }

    var name: String {
        switch self {
        case .squadCar: "Squad Car"
        case .ambulance: "Ambulance"
        case .fireEngine: "Fire Engine"
        case .fireworks: "Fireworks"
        case .party: "Party"
        case .candle: "Candle"
        case .lightning: "Lightning"
        case .paparazzi: "Paparazzi"
        case .tvScreen: "TV Screen"
        }
    }
}

private func lerp(_ a: Int, _ b: Int, _ f: Double) -> Int {
    Int((Double(a) + Double(b - a) * f).rounded())
}

/// A named look: what each light should be set to. Lights not in the scene are left alone.
struct LightScene: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    /// SF Symbol for its button.
    var symbol = "lightbulb.fill"
    /// Seconds to fade from whatever the lights are at to this scene. 0 cuts straight to it.
    var fade = 3.0
    /// Light id to its state.
    var lights: [String: LightState]
}

/// The saved scenes: `~/Library/Application Support/jim-production/Scenes.json`.
/// A bad file is reported and left alone, never overwritten or migrated.
struct SceneFile: Codable {
    var scenes: [LightScene]

    static var url: URL {
        URL.applicationSupportDirectory.appending(path: "jim-production/Scenes.json")
    }

    /// nil when there is no file yet.
    static func load(from url: URL = url) throws -> SceneFile? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(SceneFile.self, from: Data(contentsOf: url))
    }

    func save(to url: URL = url) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

/// What each light was last set to: `~/Library/Application Support/jim-production/Lights.json`.
/// Sent again whenever a light links, so one that lost power comes back as it was set (owner, 30 Dec
/// 2026). A bad file is reported and left alone, never overwritten or migrated.
struct LightFile: Codable {
    /// Light id to its setting.
    var settings: [String: LightState]

    static var url: URL {
        URL.applicationSupportDirectory.appending(path: "jim-production/Lights.json")
    }

    /// nil when there is no file yet.
    static func load(from url: URL = url) throws -> LightFile? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(LightFile.self, from: Data(contentsOf: url))
    }

    func save(to url: URL = url) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

/// A scene being faded to.
struct SceneFade {
    let scene: LightScene
    let from: [String: LightState]
    let startedAt: Double
    let duration: Double
}

extension Fleet {
    // MARK: Lights from the radio

    /// A light's final frame for `state` went out.
    func lightDelivered(_ id: String, _ state: LightState) {
        guard let l = light(id) else { return }
        l.delivered = state
        l.log.command("Sent \(state.text)")
    }

    /// The light answered the power check.
    func lightReported(_ id: String, on: Bool, at t: Double) {
        guard let l = light(id) else { return }
        if l.reportedOn != on || l.reportedAt == nil { l.log.info("The light says it is \(on ? "on" : "in standby")") }
        if let want = l.delivered, want.on != on {
            l.log.warning("We set it \(want.on ? "on" : "off"), but it says \(on ? "on" : "standby")")
        }
        l.reportedOn = on
        l.reportedAt = t
    }

    func lightSignal(_ id: String, rssi: Int) {
        guard let l = light(id) else { return }
        l.rssi = rssi
        l.seenAt = now()
    }

    /// A light's link came up or went. The light can't say what it is showing, and it may have lost
    /// power while we were away, so its setting is sent again every time it becomes ready.
    func lightLinkChanged(_ l: Light, _ phase: LinkPhase, note: String?) {
        if let note {
            if case .failed = phase { l.log.warning(note) } else { l.log.info(note) }
        }
        if l.link.isLinked, !phase.isLinked {
            // What we sent may no longer hold.
            l.delivered = nil
            l.reportedOn = nil
            l.reportedAt = nil
            if let f = fade, f.from[l.id] != nil {
                // Out of the fade: it comes back at the scene's setting.
                var from = f.from
                from[l.id] = nil
                fade = SceneFade(scene: f.scene, from: from, startedAt: f.startedAt, duration: f.duration)
                l.state = f.scene.lights[l.id] ?? l.state
            }
            if let s = l.state, l.model != nil { l.log.info("It will be set to \(s.text) again when it links") }
        }
        let wasReady = l.ready
        l.link = phase
        if !wasReady, l.controllable, let s = l.state {
            l.log.command("Linked: setting it to \(s.text), as it was last set here")
            send(l, s)
        }
    }

    /// Sends a light's new output: to the radio, or for a simulated light to its mock panel.
    func send(_ l: Light, _ state: LightState) {
        if l.simulated { mockLights?.set(l.id, to: state) } else { transport?.setLight(l.id, to: state) }
    }

    func scenesSaved() {
        guard let scenesURL, scenesError == nil else { return }
        do { try SceneFile(scenes: scenes).save(to: scenesURL) } catch { log.alarm("Couldn't save the scenes: \(error.localizedDescription)") }
    }

    // MARK: Saved settings

    /// What each real light should be showing: where its fade is going, or what it was last set to.
    var lightSettings: [String: LightState] {
        var out: [String: LightState] = [:]
        for l in lights where !l.simulated {
            if let f = fade, f.from[l.id] != nil, let target = f.scene.lights[l.id] { out[l.id] = target } else { out[l.id] = l.state }
        }
        return out
    }

    /// The saved settings, given to the lights before any of them links.
    func restore(_ file: LightFile) {
        for l in lights where !l.simulated { l.state = file.settings[l.id] }
    }

    /// A light's setting changed: Lights.json is written within a second. Not on every step of a
    /// slider or a fade.
    func lightSettingsChanged() {
        guard lightsURL != nil, lightsError == nil, !lightsSaveQueued else { return }
        lightsSaveQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.saveLightSettings() }
    }

    /// Writes Lights.json now. Also called before the app quits.
    func saveLightSettings() {
        lightsSaveQueued = false
        guard let lightsURL, lightsError == nil else { return }
        do { try LightFile(settings: lightSettings).save(to: lightsURL) } catch { log.alarm("Couldn't save the lights' settings: \(error.localizedDescription)") }
    }

    // MARK: Scenes

    /// Neewer lights have no fade of their own, so the app works out each light's level at this
    /// step. What reaches a real panel is paced separately by its `LightSender`.
    static let fadeStep = 0.1
    static let maxFade = 60.0

    func scene(_ id: UUID) -> LightScene? { scenes.first { $0.id == id } }

    /// The lights' current settings as a new scene, named "Scene N". Lights we haven't set are left out.
    @discardableResult
    func newSceneFromLights() -> LightScene {
        var n = scenes.count + 1
        while scenes.contains(where: { $0.name == "Scene \(n)" }) { n += 1 }
        let scene = LightScene(name: "Scene \(n)", lights: currentLights())
        scenes.append(scene)
        log.info("New scene \(scene.name) from the lights: \(describe(scene))")
        return scene
    }

    /// Replaces a scene's settings with the lights' current ones.
    func updateFromLights(_ id: UUID) {
        guard let i = scenes.firstIndex(where: { $0.id == id }) else { return }
        scenes[i].lights = currentLights()
        log.info("Scene \(scenes[i].name) updated from the lights: \(describe(scenes[i]))")
    }

    func deleteScene(_ id: UUID) {
        guard let i = scenes.firstIndex(where: { $0.id == id }) else { return }
        log.info("Deleted scene \(scenes[i].name)")
        scenes.remove(at: i)
    }

    private func currentLights() -> [String: LightState] {
        Dictionary(uniqueKeysWithValues: lights.compactMap { l in l.state.map { (l.id, $0) } })
    }

    func describe(_ scene: LightScene) -> String {
        lights.compactMap { l in scene.lights[l.id].map { "\(l.name) \($0.text)" } }.joined(separator: ", ")
    }

    /// The scene every light currently matches, if any.
    var activeScene: LightScene? {
        guard fade == nil else { return nil }
        return scenes.first { scene in
            !scene.lights.isEmpty && scene.lights.allSatisfy { id, state in light(id)?.state == state }
        }
    }

    /// Fades every light in `scene` to its setting. A light whose model we don't know, or that
    /// can't show the setting, is skipped with a warning in its log. A light that isn't linked takes
    /// the setting as its own and is sent it when it links. A linked light that has never been set
    /// is cut straight to the scene: a fade would have to guess where it starts.
    func apply(_ scene: LightScene) {
        let t = now()
        var from: [String: LightState] = [:]
        for (id, target) in scene.lights {
            guard let l = light(id) else { continue }
            if let why = cantShow(l, target) {
                l.log.warning("Scene \(scene.name) wants \(target.text): not sent, \(why)")
            } else if !l.ready {
                l.state = target
                l.log.command("Scene \(scene.name): not linked, so it will be set to \(target.text) when it links")
            } else if let start = l.state {
                from[id] = start
                l.log.command("Scene \(scene.name): \(scene.fade > 0 ? "fading to \(target.text) over \(fadeText(scene.fade))" : "cut to \(target.text)")")
            } else {
                from[id] = target
                l.log.command("Scene \(scene.name): cut to \(target.text) (it had never been set, so no fade)")
            }
        }
        log.command("Scene \(scene.name)")
        fade = SceneFade(scene: scene, from: from, startedAt: t, duration: scene.fade)
        lightSettingsChanged()
        fadeTimer?.invalidate()
        stepFade()
        guard fade != nil else { return }
        fadeTimer = Timer.scheduledTimer(withTimeInterval: Self.fadeStep, repeats: true) { [weak self] _ in self?.stepFade() }
    }

    /// Why `l` can never show `state`, or nil if it can. Whether it is linked is another matter.
    func cantShow(_ l: Light, _ state: LightState) -> String? {
        guard let model = l.model else { return "its model isn't known" }
        guard model.fit(state) != nil else { return "a \(model.text) can't show \(state.colour.kind.rawValue.lowercased())" }
        return nil
    }

    func stepFade() {
        guard let f = fade else { fadeTimer?.invalidate(); return }
        let progress = f.duration > 0 ? min(1, (now() - f.startedAt) / f.duration) : 1
        for (id, start) in f.from {
            guard let l = light(id), let target = f.scene.lights[id] else { continue }
            let next = start.blend(to: target, progress)
            guard next != l.state else { continue }
            l.state = next
            send(l, next)
        }
        if progress >= 1 {
            fade = nil
            fadeTimer?.invalidate()
            for id in f.from.keys { light(id)?.log.info("Scene \(f.scene.name) reached: \(f.scene.lights[id]?.text ?? "")") }
        }
    }

    /// Sets one light (its page's controls, All On and All Off). Ends any fade. A light that isn't
    /// linked takes the setting as its own and is sent it when it links.
    func set(_ l: Light, to state: LightState) {
        if let why = cantShow(l, state) {
            l.log.warning("Not sent: \(why)")
            return
        }
        guard let state = l.model?.fit(state) else { return }
        endFade()
        guard state != l.state else { return }
        l.state = state
        lightSettingsChanged()
        if l.ready { send(l, state) } else { l.log.command("Not linked: it will be set to \(state.text) when it links") }
    }

    private func endFade() {
        guard fade != nil else { return }
        fade = nil
        fadeTimer?.invalidate()
        lightSettingsChanged()
    }

    // MARK: All lights

    /// Lights that can be given a setting: every one whose model we know, linked or not.
    var settableLights: [Light] { lights.filter { $0.model != nil } }

    /// Every light to standby at once. Their brightness and colour are kept for All On. One that
    /// isn't linked is sent standby when it links.
    func allLightsOff() {
        let ls = settableLights
        guard !ls.isEmpty else { return }
        log.command("All lights off")
        for l in ls {
            var s = l.state ?? l.model?.startingState ?? LightState.white(50, 5600)
            s.on = false
            set(l, to: s)
        }
    }

    /// Every light back on at what it was last set to. A light that has never been set is left
    /// alone: there is nothing to go back to.
    func allLightsOn() {
        let ls = settableLights
        guard !ls.isEmpty else { return }
        log.command("All lights on")
        for l in ls {
            guard var s = l.state else {
                l.log.info("All On: left alone, it has never been set here")
                continue
            }
            s.on = true
            set(l, to: s)
        }
    }

    // MARK: Identify

    static let identifyFlashes = 3
    static let identifyStep = 0.8

    /// Flashes a light (off and on, or on and off) three times so it can be found on set, then puts
    /// it back to its setting. Needs a known setting; not during a fade.
    func identify(_ l: Light) {
        guard canIdentify(l), let s = l.state else { return }
        l.log.command("Identify: flashing \(Self.identifyFlashes) times")
        identifying.insert(l.id)
        var flash = s
        flash.on.toggle()
        if flash.on { flash.brightness = max(flash.brightness, 50) }
        for i in 0..<(Self.identifyFlashes * 2) {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.identifyStep * Double(i)) { [weak self, weak l] in
                guard let self, let l, l.controllable, let now = l.state else { return }
                self.send(l, i.isMultiple(of: 2) ? flash : now)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.identifyStep * Double(Self.identifyFlashes * 2)) { [weak self, weak l] in
            guard let self, let l else { return }
            self.identifying.remove(l.id)
            if l.controllable, let now = l.state { self.send(l, now) }
        }
    }

    func canIdentify(_ l: Light) -> Bool {
        l.controllable && l.state != nil && fade == nil && !identifying.contains(l.id)
    }

    // MARK: Editing scenes

    /// Sets one light's part of a scene to what the light is set to now.
    func takeLight(_ l: Light, into id: UUID) {
        guard let i = scenes.firstIndex(where: { $0.id == id }), let s = l.state else { return }
        scenes[i].lights[l.id] = s
        log.info("Scene \(scenes[i].name): \(l.name) now \(s.text)")
    }

    /// Takes a light out of a scene: the scene then leaves it as it is.
    func leaveOut(_ l: Light, of id: UUID) {
        guard let i = scenes.firstIndex(where: { $0.id == id }), scenes[i].lights[l.id] != nil else { return }
        scenes[i].lights[l.id] = nil
        log.info("Scene \(scenes[i].name): \(l.name) left out")
    }

    /// `--fake-lights`: the production's eight panels as mock lights (six 660 PRO RGB, two CB120B),
    /// and Day, Night and Red scenes for them. The mocks go through the same sender, pacing and
    /// frames as real lights (`MockLights`). In memory only: nothing is saved, and saved scenes are
    /// left alone this run.
    func addFakeLights() {
        let models: [LightModel] = Array(repeating: .rgb660Pro, count: 6) + [.cb120b, .cb120b]
        let fakes = models.enumerated().map { i, model in
            Light(DeviceRecord(kind: .light, mac: "SIM-LIGHT-\(i + 1)", node: nil, name: "LIGHT \(i + 1)", model: model),
                  logDirectory: nil, model: model, simulated: true)
        }
        func scene(_ name: String, _ symbol: String, _ state: (Light) -> LightState?) -> LightScene {
            LightScene(name: name, symbol: symbol, lights: Dictionary(uniqueKeysWithValues: fakes.compactMap { l in state(l).map { (l.id, $0) } }))
        }
        let day = scene("Day", "sun.max.fill") { $0.model == .cb120b ? .white(70, 5600) : .white(80, 5600) }
        let night = scene("Night", "moon.fill") { $0.model == .cb120b ? .white(15, 2700, gm: 5) : .white(25, 3200) }
        let red = scene("Red", "drop.fill") {
            $0.model == .cb120b ? LightState(on: false, brightness: 0, colour: .white(kelvin: 2700, gm: 0))
                : LightState(on: true, brightness: 40, colour: .colour(hue: 0, saturation: 100))
        }
        addSimulated(fakes)
        let mocks = MockLights(fleet: self)
        mockLights = mocks
        for l in fakes { mocks.add(l) }
        if scenesURL != nil { log.info("Scenes aren't saved this run: --fake-lights brings its own Day, Night and Red") }
        scenesURL = nil
        scenes = [day, night, red]
        var start = day
        start.fade = 0
        apply(start)
    }
}

/// "3 s", "1.5 s", "Cut".
func fadeText(_ seconds: Double) -> String {
    if seconds <= 0 { return "Cut" }
    return seconds == seconds.rounded() ? "\(Int(seconds)) s" : String(format: "%.1f s", seconds)
}
