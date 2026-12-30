import SwiftUI

/// System colours and text styles, so the app follows the Mac's appearance and accessibility
/// settings. Glass is for controls floating over content (toolbars, buttons, the status capsule);
/// cards are content and stay solid so live values read at a glance.
enum Theme {
    static let text = Color.primary
    static let textDim = Color.secondary
    static let accent = Color.accentColor
    static let good = Color.green
    static let recording = Color.red
    static let warning = Color.orange
    static let error = Color.red
    static let wave = Color.teal
    /// Behind a badge that isn't saying anything urgent.
    static let quietFill = Color.secondary.opacity(0.18)
    static let cardShape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    static let labelFont = Font.caption.weight(.medium)
    static let valueFont = Font.callout.monospacedDigit()
    static let titleFont = Font.title3.weight(.semibold)
    static let stateFont = Font.headline.monospacedDigit()

    static func color(_ s: Health.Severity) -> Color {
        switch s {
        case .ok: .clear
        case .warning: warning
        case .alarm: error
        }
    }
}

/// "now", "4 s ago", "2 min ago".
func ageText(_ seconds: Double?) -> String {
    guard let s = seconds else { return "never" }
    if s < 1.5 { return "now" }
    if s < 120 { return "\(Int(s)) s ago" }
    return "\(Int(s / 60)) min ago"
}

extension DeviceKind: Identifiable {
    var id: Self { self }

    var addTitle: String {
        switch self {
        case .recorder: "Add Microphone…"
        case .timecode: "Add Timecode Box…"
        case .light: "Add Light…"
        }
    }

    /// The section's icon colour, like a System Settings pane.
    var tint: Color {
        switch self {
        case .recorder: .red
        case .timecode: .blue
        case .light: .orange
        }
    }

    var symbol: String {
        switch self {
        case .recorder: "mic"
        case .timecode: "clock"
        case .light: "lightbulb"
        }
    }
}

/// Where a card leads.
enum Route: Hashable {
    case recorder(String), timecode(String), light(String)
    /// A lighting scene's settings. Opening it never applies it.
    case scene(UUID)
}
