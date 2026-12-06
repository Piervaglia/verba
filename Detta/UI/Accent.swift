import AppKit
import SwiftUI

/// The one colour Verba speaks in: the voice in the ball, the light round the screen, the
/// colour picked in Settings › Look. Yellow by default. The same seven colours are offered on
/// the website, so what someone picks there is what they find here.
///
/// The yellow recovery chip is left out on purpose: it means "your text did not arrive", and
/// a warning has to look the same whatever colour was chosen.
enum Accent: String, CaseIterable, Identifiable {
    case yellow, orange, coral, pink, violet, blue, mint

    var id: String { rawValue }
    var name: String { rawValue.capitalized }

    /// sRGB, matching the website's swatches. Yellow stays the system yellow, as it always was.
    var nsColor: NSColor {
        switch self {
        case .yellow: return .systemYellow
        case .orange: return Self.srgb(0xF5, 0x9A, 0x3C)
        case .coral: return Self.srgb(0xF2, 0x78, 0x6D)
        case .pink: return Self.srgb(0xE7, 0x7F, 0xC0)
        case .violet: return Self.srgb(0xA0, 0x8C, 0xF6)
        case .blue: return Self.srgb(0x5E, 0xAA, 0xF2)
        case .mint: return Self.srgb(0x4E, 0xC9, 0xA2)
        }
    }

    var color: Color { Color(nsColor: nsColor) }

    /// How far round the colour wheel this colour sits from yellow, in turns (0...1). The light
    /// round the screen is drawn in yellows and turned by this much, so every colour keeps the
    /// same drifting, paler-in-places character.
    var hueTurn: CGFloat {
        guard self != .yellow else { return 0 }
        return (Self.hue(of: nsColor) - Self.hue(of: Self.srgb(0xFF, 0xD1, 0x1A)) + 1)
            .truncatingRemainder(dividingBy: 1)
    }

    /// How much softer this colour is than yellow, so a pastel choice gives a pastel light.
    var saturationScale: CGFloat {
        guard self != .yellow else { return 1 }
        let mine = (nsColor.usingColorSpace(.sRGB) ?? nsColor).saturationComponent
        return min(1, mine / (Self.srgb(0xFF, 0xD1, 0x1A).usingColorSpace(.sRGB)?.saturationComponent ?? 1))
    }

    // MARK: Preference

    static let changed = Notification.Name("AccentChanged")
    private static let key = "accentColour"

    /// Read every frame by the light, so it is kept in memory.
    private static var stored = Accent(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .yellow

    static var current: Accent {
        get { stored }
        set {
            stored = newValue
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    // MARK: Helpers

    private static func srgb(_ red: Int, _ green: Int, _ blue: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }

    private static func hue(of color: NSColor) -> CGFloat {
        (color.usingColorSpace(.sRGB) ?? color).hueComponent
    }

    /// The same colour turned round the wheel, keeping its saturation, brightness and alpha.
    static func turn(_ color: CGColor, by turns: CGFloat, saturation scale: CGFloat = 1) -> CGColor {
        guard turns != 0 || scale != 1, let ns = NSColor(cgColor: color)?.usingColorSpace(.sRGB) else { return color }
        let hue = (ns.hueComponent + turns).truncatingRemainder(dividingBy: 1)
        return NSColor(hue: hue, saturation: ns.saturationComponent * scale, brightness: ns.brightnessComponent,
                       alpha: ns.alphaComponent).usingColorSpace(.sRGB)?.cgColor ?? color
    }
}
