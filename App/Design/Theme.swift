import SwiftUI

/// Alcyone's look: neutral graphite with dark navy as its one colour (the approved mockups, 2 December 2026).
/// Colours are kept as plain RGB so the tests can check their contrast.
struct RGB: Equatable {
    let r: Double, g: Double, b: Double

    init(_ hex: UInt32) {
        r = Double((hex >> 16) & 0xFF) / 255
        g = Double((hex >> 8) & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
    }

    init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }

    var color: Color { Color(red: r, green: g, blue: b) }

    /// This colour at `alpha` over `ground`, as it shows on screen.
    func over(_ ground: RGB, alpha: Double) -> RGB {
        RGB(r: r * alpha + ground.r * (1 - alpha), g: g * alpha + ground.g * (1 - alpha), b: b * alpha + ground.b * (1 - alpha))
    }

    /// WCAG relative luminance.
    var luminance: Double {
        func channel(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }

    func contrast(with other: RGB) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

enum Theme {
    static let groundRGB = RGB(0x0A0B0D)
    static let textRGB = RGB(0xF2F3F5)
    static let secondaryAlpha = 0.62
    static let navyRGB = RGB(0x3A5DB8)      // switches, slider fills, selected rings, progress
    static let midnightRGB = RGB(0x1C3366)  // the glow behind screens
    static let skyRGB = RGB(0xA9BFF0)       // links and active icons: navy that reads as text

    static let ground = groundRGB.color
    static let text = textRGB.color
    static let secondary = textRGB.color.opacity(secondaryAlpha)
    static let navy = navyRGB.color
    static let midnight = midnightRGB.color
    static let sky = skyRGB.color
    static let surface = Color.white.opacity(0.06)
    static let surfaceRaised = Color.white.opacity(0.09)

    /// The big screen titles. A bundled display face replaces the rounded system one once it is in the app.
    static func title(_ size: CGFloat = 34) -> Font { .system(size: size, weight: .heavy, design: .default) }
    static let heading = Font.system(size: 21, weight: .bold)
    static let body = Font.system(size: 15, weight: .medium)
    static let caption = Font.system(size: 13)
}
