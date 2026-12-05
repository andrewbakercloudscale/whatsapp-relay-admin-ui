import AppKit
import SwiftUI

/// Colours, cards, pills and buttons shared by every screen.
enum Theme {
    static let brand = Color(light: "#16a34a", dark: "#22c55e")
    static let green = Color(light: "#16a34a", dark: "#4ade80")
    static let amber = Color(light: "#d97706", dark: "#fbbf24")
    static let red = Color(light: "#dc2626", dark: "#f87171")
    static let blue = Color(light: "#2563eb", dark: "#60a5fa")
    static let teal = Color(light: "#0d9488", dark: "#2dd4bf")
    static let purple = Color(light: "#9333ea", dark: "#c084fc")
    static let orange = Color(light: "#ea580c", dark: "#fb923c")
    static let slate = Color(light: "#64748b", dark: "#94a3b8")
    static let linkedIn = Color(hex: "#0a66c2")

    static let cardFill = Color(light: "#ffffff", dark: "#25252a").opacity(0.75)
    /// Strong enough that each card reads as its own panel against the window.
    static let cardStroke = Color(light: "#8f99aa", dark: "#5f6575")

    static let brandNS = NSColor(srgbRed: 0.145, green: 0.827, blue: 0.4, alpha: 1)  // #25D366
}

extension Health {
    var color: Color {
        switch self {
        case .healthy: return Theme.green
        case .working: return Theme.amber
        case .broken: return Theme.red
        case .unknown: return Theme.slate
        }
    }

    var nsColor: NSColor {
        switch self {
        case .healthy: return Theme.brandNS
        case .working: return .systemOrange
        case .broken: return .systemRed
        case .unknown: return .secondaryLabelColor
        }
    }
}

extension Color {
    init(hex: String) {
        let v = UInt64(hex.dropFirst(), radix: 16) ?? 0
        self.init(.sRGB, red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255,
                  blue: Double(v & 0xff) / 255, opacity: 1)
    }

    /// A colour with its own light and dark step, not an automatic flip.
    init(light: String, dark: String) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(Color(hex: isDark ? dark : light))
        })
    }
}

/// A rounded panel with a tinted title band.
struct Card<Content: View>: View {
    var title: String?
    var symbol: String?
    var tint: Color = Theme.brand
    var trailing: AnyView?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                HStack(spacing: 7) {
                    if let symbol {
                        Image(systemName: symbol).font(.callout.weight(.bold)).foregroundStyle(tint)
                    }
                    Text(title).font(.headline)
                    Spacer()
                    trailing
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(UnevenRoundedRectangle(topLeadingRadius: 12, topTrailingRadius: 12, style: .continuous).fill(tint.opacity(0.13)))
                .overlay(alignment: .bottom) { Rectangle().fill(tint.opacity(0.35)).frame(height: 1) }
            }
            VStack(alignment: .leading, spacing: 10) { content }.padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1.5))
        .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
    }
}

/// A coloured capsule: status in the header, small facts in cards.
struct Pill: View {
    let text: String
    var symbol: String?
    var color: Color
    var large = false

    var body: some View {
        HStack(spacing: large ? 6 : 3) {
            if let symbol {
                Image(systemName: symbol)
            } else if large {
                Circle().fill(color).frame(width: 8, height: 8)
            }
            Text(text)
        }
        .font(large ? .callout.weight(.semibold) : .caption.weight(.semibold))
        .foregroundStyle(color)
        .padding(.horizontal, large ? 12 : 7).padding(.vertical, large ? 6 : 3)
        .background(Capsule().fill(color.opacity(0.14)))
        .fixedSize()
    }
}

/// A coloured square with a white symbol: the app's tile, stat tiles.
struct SymbolTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 26

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: [color, color.opacity(0.75)], startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.48, weight: .semibold)).foregroundStyle(.white))
    }
}

/// Solid capsule: the main action of a card.
struct FilledButton: ButtonStyle {
    var color: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(LinearGradient(colors: [color, color.opacity(0.82)], startPoint: .top, endPoint: .bottom)))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

/// Tinted capsule: secondary actions.
struct PillButton: ButtonStyle {
    var color: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(Capsule().fill(color.opacity(configuration.isPressed ? 0.24 : 0.13)))
            .contentShape(Capsule())
    }
}

/// Menu bar image in the health colour. MenuBarExtra draws SwiftUI labels as templates
/// (monochrome), so the coloured version has to be a non-template NSImage.
enum MenuBarIcon {
    static func image(symbol: String, health: Health) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            .applying(.init(paletteColors: [health.nsColor]))
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "WhatsApp Relay")?
            .withSymbolConfiguration(config) ?? NSImage()
        image.isTemplate = false
        return image
    }
}
