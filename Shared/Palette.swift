import SwiftUI
import UIKit

/// Colour tokens. Every foreground token meets WCAG AA (4.5:1) on `background` and `surface` in both appearances.
enum Palette {
    static let background = dynamic(light: 0xF5F6F7, dark: 0x090B0E)
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x14181D)
    static let elevated = dynamic(light: 0xECEFF2, dark: 0x1E242C)
    static let hairline = dynamic(light: 0xDDE2E7, dark: 0x262D36)
    static let track = dynamic(light: 0xE1E6EB, dark: 0x252C35)

    static let textPrimary = dynamic(light: 0x10151B, dark: 0xF4F6F8)
    static let textSecondary = dynamic(light: 0x55606D, dark: 0x9BA5B2)

    static let recovery = dynamic(light: 0x0B7A53, dark: 0x56D9A4)
    static let strain = dynamic(light: 0x1764C0, dark: 0x60ACFF)
    static let sleep = dynamic(light: 0x6650CC, dark: 0xA99BFF)
    /// Darkest in both appearances, matching how deep sleep is usually read.
    static let sleepDeep = dynamic(light: 0x3B2A8F, dark: 0x6F5BE0)
    static let heart = dynamic(light: 0xC2323E, dark: 0xFF7B81)
    static let energy = dynamic(light: 0x8A5C08, dark: 0xF1BD68)
    static let caution = dynamic(light: 0x9A4B0B, dark: 0xFFA466)

    static let action = dynamic(light: 0x10261D, dark: 0xD9F7E9)
    static let onAction = dynamic(light: 0xF4FFFA, dark: 0x0B1F17)

    /// Zones 1–5. Ordered by lightness as well as hue so the order survives colour blindness.
    static let zones: [Color] = [
        dynamic(light: 0x7F93A8, dark: 0x6F8296),
        dynamic(light: 0x3E86D6, dark: 0x60ACFF),
        dynamic(light: 0x1C9468, dark: 0x56D9A4),
        dynamic(light: 0xC9851B, dark: 0xF1BD68),
        dynamic(light: 0xC2323E, dark: 0xFF7B81),
    ]

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        #if os(watchOS)
        // The watch is always dark.
        Color(uiColor: UIColor(hex: dark))
        #else
        // SwiftUI resolves colours on its render thread, so this closure must not belong to the main actor.
        Color(uiColor: UIColor { @Sendable traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
        #endif
    }
}

private extension UIColor {
    nonisolated convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
