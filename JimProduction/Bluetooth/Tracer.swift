import Foundation

/// One line per event, our clock and the wall clock, flushed as it goes so a trace survives a
/// crash or a kill. Called on the radio queue only.
final class Tracer {
    private let handle: FileHandle
    private let wall: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    init(path: String) {
        FileManager.default.createFile(atPath: path, contents: nil)
        guard let h = FileHandle(forWritingAtPath: path) else { fatalError("Can't write the trace to \(path)") }
        handle = h
        line("# trace started, \(Date())")
    }

    func line(_ text: String) {
        let s = String(format: "%.3f ", ProcessInfo.processInfo.systemUptime) + wall.string(from: Date()) + " " + text + "\n"
        handle.write(Data(s.utf8))
    }
}
