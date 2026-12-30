import Accelerate
import AVFoundation

/// One finished audio check, or a stream the operator opened: when, what it heard, its waveform, and the sound itself as a WAV.
/// The sound is the Bluetooth monitor stream (16 kHz mono), not the recording on the card.
struct SavedCheck: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    /// Something above `Health.noSignalDB` was heard.
    let signal: Bool
    /// Enough audio arrived to judge.
    let arrived: Bool
    /// The loudest 20 ms block's RMS, dBFS.
    let loudest: Float
    /// The waveform: lowest and highest sample of each equal slice, -1...1.
    let low: [Float]
    let high: [Float]
    let seconds: Double
    /// The WAV's name beside `checks.json`. nil when no audio arrived or nothing is saved.
    var file: String?
    /// true: the operator had its page open or was listening. nil or false: an audio check.
    var live: Bool?

    var result: String { signal ? "signal" : arrived ? "no signal" : "no audio arrived" }

    static let slices = 240

    /// The samples' extremes in `slices` equal slices.
    static func outline(_ samples: [Float]) -> (low: [Float], high: [Float]) {
        guard !samples.isEmpty else { return ([], []) }
        let n = min(slices, samples.count)
        var low = [Float](repeating: 0, count: n), high = low
        samples.withUnsafeBufferPointer { all in
            for i in 0..<n {
                let from = i * all.count / n, to = (i + 1) * all.count / n
                vDSP_minv(all.baseAddress! + from, 1, &low[i], vDSP_Length(to - from))
                vDSP_maxv(all.baseAddress! + from, 1, &high[i], vDSP_Length(to - from))
            }
        }
        return (low, high)
    }
}

/// A microphone's last 10 audio checks and opened streams together, newest first, kept in
/// `~/Library/Application Support/unpleasant-production/Checks/<mac>/`.
@Observable
final class CheckArchive {
    static let keep = 10

    private(set) var checks: [SavedCheck] = []
    /// Set when the saved list could not be read. Nothing is written until it is fixed.
    private(set) var problem: String?
    @ObservationIgnored private let directory: URL?
    private var index: URL? { directory?.appending(path: "checks.json") }

    /// `directory` nil keeps the checks in memory (replays, tests), without sound.
    init(directory: URL?) {
        self.directory = directory
        guard let index, FileManager.default.fileExists(atPath: index.path) else { return }
        do {
            checks = try JSONDecoder().decode([SavedCheck].self, from: Data(contentsOf: index))
        } catch {
            problem = "Can't read \(index.path): \(error.localizedDescription). Fix or remove it; audio checks won't be saved until then."
        }
    }

    func url(_ c: SavedCheck) -> URL? { c.file.flatMap { directory?.appending(path: $0) } }

    /// Keeps a check and drops the oldest past `keep`. Throws if it couldn't be written; it is
    /// still listed until the app closes.
    func add(samples: [Float], date: Date, signal: Bool, arrived: Bool, loudest: Float, live: Bool = false) throws {
        let (low, high) = SavedCheck.outline(samples)
        var check = SavedCheck(id: UUID(), date: date, signal: signal, arrived: arrived, loudest: loudest, low: low, high: high,
                               seconds: Double(samples.count) / MonitorDecoder.sampleRate, file: nil, live: live)
        var failure: Error?
        if let directory, problem == nil, !samples.isEmpty {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let name = date.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
                                                    timeZone: .current, calendar: .init(identifier: .gregorian))) + ".wav"
                try Self.write(samples, to: directory.appending(path: name))
                check.file = name
            } catch { failure = error }
        }
        checks.insert(check, at: 0)
        let dropped = checks.dropFirst(Self.keep)
        checks = Array(checks.prefix(Self.keep))
        if let index, let directory, problem == nil {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try JSONEncoder().encode(checks).write(to: index, options: .atomic)
                // Only the app's own files, and only once the list no longer names them.
                for old in dropped { if let u = url(old) { try? FileManager.default.removeItem(at: u) } }
            } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }

    private static func write(_ samples: [Float], to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: MonitorDecoder.sampleRate, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: MonitorDecoder.sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ])
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try file.write(from: buffer)
    }
}
