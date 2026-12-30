import AppKit
import SwiftUI

/// A one-line text field with macOS's own suggestions panel off. SwiftUI's TextField can't turn it
/// off, and it opened as an empty box beside the field (owner, 29 Dec 2026). Return submits, Escape
/// cancels.
struct EntryField: NSViewRepresentable {
    @Binding var text: String
    let label: String
    var prompt = ""
    var width: CGFloat?
    var alignment = NSTextAlignment.right
    /// Digits of one width, for timecode and user bits.
    var digits = false
    var valid = true
    /// Tidies what is typed, such as adding the colons.
    var format: (String) -> String = { $0 }
    var submit: () -> Void = {}
    var cancel: () -> Void = {}
    @Environment(\.isEnabled) private var enabled

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField(string: text)
        f.isAutomaticTextCompletionEnabled = false
        f.bezelStyle = .roundedBezel
        f.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.alignment = alignment
        f.font = digits ? .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) : .systemFont(ofSize: NSFont.systemFontSize)
        f.placeholderString = prompt
        f.setAccessibilityLabel(label)
        f.delegate = context.coordinator
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.owner = self
        if f.stringValue != text { f.stringValue = text }
        f.isEnabled = enabled
        f.textColor = valid ? .labelColor : .systemRed
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        CGSize(width: width ?? proposal.width ?? 200, height: nsView.intrinsicContentSize.height)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var owner: EntryField
        init(_ owner: EntryField) { self.owner = owner }

        func controlTextDidChange(_ n: Notification) {
            guard let f = n.object as? NSTextField else { return }
            let tidy = owner.format(f.stringValue)
            if tidy != f.stringValue {
                // Keep the insertion point after the same characters, not counting separators.
                let editor = f.currentEditor()
                let at = editor?.selectedRange.location ?? tidy.count
                let kept = GroupedText.characters(String(f.stringValue.prefix(at))).count
                f.stringValue = tidy
                editor?.selectedRange = NSRange(location: GroupedText.position(after: kept, in: tidy), length: 0)
            }
            owner.text = f.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline(_:)): owner.submit()
            case #selector(NSResponder.cancelOperation(_:)): owner.cancel()
            default: return false
            }
            return true
        }
    }
}

/// Text in pairs, as in 10:30:00:00 or 11 05 26 00.
enum GroupedText {
    static func characters(_ s: String) -> String { s.filter { $0.isASCII && ($0.isLetter || $0.isNumber) } }

    /// The first eight letters and digits, in pairs.
    static func pairs(_ s: String, separator: String) -> String {
        let c = Array(characters(s).prefix(8))
        return stride(from: 0, to: c.count, by: 2).map { String(c[$0..<min($0 + 2, c.count)]) }.joined(separator: separator)
    }

    /// Where the insertion point goes to sit after `count` letters and digits.
    static func position(after count: Int, in s: String) -> Int {
        var seen = 0
        for (i, c) in s.enumerated() {
            if seen == count { return i }
            if !characters(String(c)).isEmpty { seen += 1 }
        }
        return s.count
    }
}

/// Typing a timecode for one unit, or giving it the Mac's time of day.
struct TimecodeEntry: View {
    let mac: String
    @Environment(Fleet.self) private var fleet
    @State private var draft = ""

    var body: some View {
        let rate = fleet.recorder(mac)?.frameRate ?? fleet.timecodeBox(mac)?.frameRate
        let typed = rate.flatMap { Timecode(typed: draft, rate: $0) }
        let complete = GroupedText.characters(draft).count == 8
        LabeledContent {
            VStack(alignment: .trailing, spacing: 8) {
                HStack {
                    EntryField(text: $draft, label: "Timecode to set", prompt: "HH:MM:SS:FF", width: 120, digits: true,
                               valid: !complete || typed != nil, format: { GroupedText.pairs($0, separator: ":") },
                               submit: { set(typed) }, cancel: { draft = "" })
                    Button("Set") { set(typed) }.disabled(typed == nil)
                }
                Button("Use Time of Day…") { fleet.confirming = .setTimeOfDay(mac) }
            }
            .disabled(!fleet.canSetTimecode(mac))
        } label: {
            Text("Set timecode")
            if fleet.timecodeSets[mac] != nil {
                Text("Setting…").foregroundStyle(Theme.accent)
            } else if complete, typed == nil, let rate {
                Text("Not a timecode at \(rate.text)").foregroundStyle(Theme.error)
            } else {
                Text("Changes only this unit. It runs on from what you set.")
            }
        }
    }

    private func set(_ timecode: Timecode?) {
        guard let timecode else { return }
        fleet.setTimecode(mac, to: .from(timecode, Date()))
        draft = ""
    }
}
