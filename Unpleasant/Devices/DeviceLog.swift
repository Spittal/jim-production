import Foundation
import os

/// One line in a device's log.
struct LogEntry: Identifiable, Hashable {
    enum Level: String { case info, command, warning, alarm }

    let id = UUID()
    let date: Date
    let level: Level
    let text: String
}

/// A device's own log: everything the link did, every command and its outcome, every state change
/// and warning. Kept in memory for the detail view and appended to
/// `~/Library/Application Support/unpleasant-production/Logs/<mac>.log`, one file per device.
@Observable
final class DeviceLog {
    private(set) var entries: [LogEntry] = []
    @ObservationIgnored private let file: FileHandle?
    @ObservationIgnored private let logger: Logger
    /// Clock for timestamps. A replay passes the log's own times.
    @ObservationIgnored var dateNow: () -> Date = Date.init
    private static let keep = 1000
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    /// `directory` nil keeps the log in memory only (replays and tests).
    init(mac: String, name: String, directory: URL?) {
        logger = Logger(subsystem: "unpleasant-production", category: name)
        guard let directory else {
            file = nil
            return
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "\(mac).log")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        file = try? FileHandle(forWritingTo: url)
        _ = try? file?.seekToEnd()
    }

    deinit { try? file?.close() }

    static var directory: URL { URL.applicationSupportDirectory.appending(path: "unpleasant-production/Logs") }

    func add(_ level: LogEntry.Level, _ text: String) {
        let entry = LogEntry(date: dateNow(), level: level, text: text)
        entries.append(entry)
        if entries.count > Self.keep { entries.removeFirst(entries.count - Self.keep) }
        switch level {
        case .alarm: logger.error("\(text, privacy: .public)")
        case .warning: logger.warning("\(text, privacy: .public)")
        default: logger.info("\(text, privacy: .public)")
        }
        if let file { file.write(Data("\(Self.stamp.string(from: entry.date)) \(level.rawValue) \(text)\n".utf8)) }
    }

    func info(_ text: String) { add(.info, text) }
    func command(_ text: String) { add(.command, text) }
    func warning(_ text: String) { add(.warning, text) }
    func alarm(_ text: String) { add(.alarm, text) }
}
