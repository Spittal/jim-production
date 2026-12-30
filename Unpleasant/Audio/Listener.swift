import AVFoundation

/// Plays one recorder's monitor stream through the default output with AVAudioEngine.
/// The engine runs only while someone is listening.
final class Listener {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: MonitorDecoder.sampleRate, channels: 1)!
    /// Blocks queued before playback starts. Bluetooth delivers in bursts; this rides over them.
    private static let prebuffer = 6
    private var queued = 0
    private(set) var isRunning = false

    init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    func start() throws {
        #if os(iOS)
        try AVAudioSession.sharedInstance().setCategory(.playback)
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
        try engine.start()
        queued = 0
        isRunning = true
    }

    func stop() {
        player.stop()
        engine.stop()
        isRunning = false
    }

    func play(_ samples: [Float]) {
        guard isRunning, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        player.scheduleBuffer(buffer)
        queued += 1
        if queued == Self.prebuffer { player.play() }
    }
}
