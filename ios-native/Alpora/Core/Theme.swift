import SwiftUI
import UIKit

/// Alpora brand palette (same as alpora.ro).
enum Brand {
    /// #2E5072 in light mode, #6993BE in dark mode.
    static let primary = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x6993BE) : UIColor(hex: 0x2E5072) })
    /// #5A7EA3 — lighter blue used for gradients and highlights.
    static let glow = Color(UIColor(hex: 0x5A7EA3))
    static let gradient = LinearGradient(colors: [Color(UIColor(hex: 0x2E5072)), Color(UIColor(hex: 0x5A7EA3))],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)
    static let danger = Color(UIColor(hex: 0xD64545))
    static let warning = Color(UIColor(hex: 0xE8A33D))
    static let success = Color(UIColor(hex: 0x3F8F5B))
    static let pro = Color(UIColor(hex: 0xC9A227))
    static let card = Color(UIColor.secondarySystemGroupedBackground)
    static let background = Color(UIColor.systemGroupedBackground)
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: alpha)
    }
}

/// Difficulty labels and colours, shared by every screen that shows a trail.
enum Difficulty: String, Codable, CaseIterable, Identifiable {
    case beginner, intermediate, advanced, expert
    var id: String { rawValue }
    var label: String {
        switch self {
        case .beginner: return "Ușor"
        case .intermediate: return "Mediu"
        case .advanced: return "Dificil"
        case .expert: return "Expert"
        }
    }
    var color: Color {
        switch self {
        case .beginner: return Brand.success
        case .intermediate: return Brand.warning
        case .advanced: return Brand.danger
        case .expert: return Color(UIColor(hex: 0x1F1F1F))
        }
    }
}

struct CardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .background(Brand.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

extension View {
    func alporaCard() -> some View { modifier(CardStyle()) }
}

/// Primary filled button used across the app.
struct PrimaryButtonStyle: ButtonStyle {
    var color: Color = Brand.primary
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .foregroundStyle(.white)
            .background(color.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

enum Format {
    static func km(_ v: Double?) -> String {
        guard let v else { return "–" }
        return String(format: v < 10 ? "%.1f km" : "%.0f km", v)
    }
    static func meters(_ v: Int?) -> String {
        guard let v else { return "–" }
        return "\(v) m"
    }
    static func duration(minutes: Int?) -> String {
        guard let m = minutes, m > 0 else { return "–" }
        let h = m / 60, r = m % 60
        if h == 0 { return "\(r) min" }
        return r == 0 ? "\(h) h" : "\(h) h \(r) min"
    }
    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ro_RO")
        f.dateFormat = "d MMMM yyyy"
        return f
    }()
    static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ro_RO")
        f.dateFormat = "d MMM, HH:mm"
        return f
    }()
}
