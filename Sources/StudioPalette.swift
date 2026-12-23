import AppKit
import SwiftUI

enum StudioPalette {
    static let bar = adaptive(light: 0xFFFFFF, dark: 0x222322)
    static let stage = adaptive(light: 0xFFFFFF, dark: 0x232423)
    static let sidebar = adaptive(light: 0xF7F7F4, dark: 0x282A28)
    static let inspector = adaptive(light: 0xFCFCFA, dark: 0x252625)
    static let field = adaptive(light: 0xF0F0EB, dark: 0x363936)
    static let canvasMat = adaptive(light: 0xF3F4F1, dark: 0x2B2E2B)
    static let selection = adaptive(light: 0xE8EEE9, dark: 0x344639)
    static let line = adaptive(light: 0xE4E5E0, dark: 0x3C3F3B)
    static let text = adaptive(light: 0x252A26, dark: 0xEFF0EC)
    static let muted = adaptive(light: 0x59625B, dark: 0xB8BFB7)
    static let accent = adaptive(light: 0x295741, dark: 0xA7D1B2)
    static let record = Color(red: 0.68, green: 0.24, blue: 0.19)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double((rgb >> 16) & 255) / 255,
                           green: Double((rgb >> 8) & 255) / 255,
                           blue: Double(rgb & 255) / 255, alpha: 1)
        })
    }
}

enum StudioAppearance: String, CaseIterable, Identifiable {
    case system = "System", light = "Light", dark = "Dark"
    var id: Self { self }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
