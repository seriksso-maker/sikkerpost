import SwiftUI
import AppKit

/// Farger og små byggeklosser for utseendet «Trygghet først».
/// Alle farger har en lys og en mørk variant som følger Macens innstilling.
enum Theme {
    static let accent      = dynamic(light: 0x0F6B5C, dark: 0x3FBFA0)
    static let accentSoft  = dynamic(light: 0xDCEFE9, dark: 0x183B34)
    static let accentText  = dynamic(light: 0x0B5548, dark: 0x8FE3CB)
    static let good        = dynamic(light: 0x1A9A6C, dark: 0x4CC995)
    static let warn        = dynamic(light: 0xB86A00, dark: 0xF0A63A)
    static let warnSoft    = dynamic(light: 0xFFF6E8, dark: 0x3A2A12)
    static let warnBorder  = dynamic(light: 0xF0D3A4, dark: 0x6B4A1C)
    static let warnText    = dynamic(light: 0x6B4208, dark: 0xF6D29C)
    static let neutralSoft = dynamic(light: 0xEEF1F0, dark: 0x2A2F2D)
    static let neutralText = dynamic(light: 0x4B5853, dark: 0xB3BFBA)
    static let muted       = dynamic(light: 0x9AA8A3, dark: 0x6C7A75)
    static let canvas      = dynamic(light: 0xF6F8F7, dark: 0x1B1E1D)
    static let card        = dynamic(light: 0xFFFFFF, dark: 0x242827)
    static let line        = dynamic(light: 0xDDE5E1, dark: 0x343D3A)

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: 1)
    }
}

/// Liten merkelapp som «Kjent avsender» eller «Mistenkelig avsender».
struct TrustTag: View {
    let assessment: SafetyAssessment

    var body: some View {
        Text(assessment.label)
            .font(.caption)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(background))
            .foregroundColor(foreground)
    }

    private var background: Color {
        switch assessment.level {
        case .suspicious: return Theme.warnSoft
        case .unknown: return Theme.neutralSoft
        default: return Theme.accentSoft
        }
    }

    private var foreground: Color {
        switch assessment.level {
        case .suspicious: return Theme.warnText
        case .unknown: return Theme.neutralText
        default: return Theme.accentText
        }
    }
}

/// Rund boble med forbokstavene til avsenderen. Mistenkelige avsendere får et utropstegn.
struct SenderAvatar: View {
    let name: String
    var suspicious = false
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            Circle().fill(suspicious ? Theme.warnSoft : Theme.accentSoft)
            if suspicious {
                Image(systemName: "exclamationmark")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundColor(Theme.warn)
            } else {
                Text(Self.initials(name))
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundColor(Theme.accentText)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    static func initials(_ name: String) -> String {
        let words = name.split { !$0.isLetter && !$0.isNumber }
        let letters = words.prefix(2).compactMap { $0.first.map(String.init) }
        return letters.joined().uppercased().isEmpty ? "?" : letters.joined().uppercased()
    }
}

/// Én linje i sikkerhetsoppsummeringen nederst i en e-post.
struct CheckLine: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).lineLimit(1)
        }
        .font(.caption)
        .foregroundColor(Theme.neutralText)
    }
}
