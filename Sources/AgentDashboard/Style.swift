import SwiftUI

extension Color {
    private init(rgb: UInt32) {
        self.init(.sRGB, red: Double((rgb >> 16) & 255) / 255,
                  green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
    static let canvas = Color(rgb: 0x171614)
    static let rail = Color(rgb: 0x131210)
    static let panel = Color(rgb: 0x1F1D1A)
    static let ink = Color(rgb: 0xF5EFE5)
    static let quiet = Color(rgb: 0xBFB5A8)
    static let line = Color(rgb: 0x39352F)
    static let ember = Color(rgb: 0xFFA779)
    static let sage = Color(rgb: 0xBBD39C)
    static let honey = Color(rgb: 0xF2C471)
    static let coral = Color(rgb: 0xFF9086)
    static let rose = Color(rgb: 0xD9ABAE)
    static let copper = Color(rgb: 0xE98C5B)
    static let sand = Color(rgb: 0xFFD09C)
    static let focusRing = Color(rgb: 0xFFE3AD)
}

/// Rising signal shared by the source rail and the local application icon.
struct SignalMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (i, height) in [0.44, 0.72, 1.0].enumerated() {
            let left = CGFloat(i) * 0.31
            let tilt = height * 0.18
            let top = 1 - height
            path.move(to: CGPoint(x: left, y: 1))
            path.addLine(to: CGPoint(x: left + 0.20, y: 1))
            path.addLine(to: CGPoint(x: left + 0.20 + tilt, y: top))
            path.addLine(to: CGPoint(x: left + tilt, y: top))
            path.closeSubpath()
        }
        return path.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width, y: rect.height))
    }
}

extension Activity {
    var color: Color {
        switch self {
        case .working: .sage
        case .blocked: .honey
        case .error: .coral
        case .stale: .rose
        case .idle, .unknown, .finished: .quiet
        }
    }
    var icon: String {
        switch self {
        case .working: "waveform"
        case .blocked: "pause.circle"
        case .error: "exclamationmark.triangle"
        case .stale: "clock.badge.exclamationmark"
        case .idle: "moon"
        case .finished: "checkmark.circle"
        case .unknown: "questionmark.circle"
        }
    }
}

extension Source {
    var tint: Color { self == .hermes ? .ember : .sand }
    var symbol: String { self == .hermes ? "square.stack.3d.up.fill" : "chevron.left.forwardslash.chevron.right" }
}

struct StatusTag: View {
    let activity: Activity
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: activity.icon).frame(width: 14).accessibilityHidden(true)
            Text(activity.rawValue)
        }.font(.system(size: 12, weight: .medium)).foregroundStyle(activity.color)
            .accessibilityElement(children: .combine)
    }
}

extension View {
    func panelStyle(_ radius: CGFloat = 10) -> some View {
        background(Color.panel, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Color.line))
    }
    func eyebrow() -> some View {
        font(.system(size: 10, weight: .medium, design: .monospaced)).tracking(0.8).foregroundStyle(Color.quiet).textCase(.uppercase)
    }
}

struct ToolIcon: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .foregroundStyle(over ? Color.ink : Color.quiet).frame(width: 30, height: 30)
                .background(Color.ink.opacity(over ? 0.085 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label).help(label).onHover { over = $0 }
    }
}
