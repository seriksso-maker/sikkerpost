import SwiftUI
import AppKit

/// Farger og små byggeklosser for utseendet «Trygghet først».
/// Alle farger har en lys og en mørk variant som følger Macens innstilling.
enum Theme {
    // Blått og nøytralt, i samme ånd som vanlige kontorprogrammer.
    static let accent      = dynamic(light: 0x0F6CBD, dark: 0x479EF5)
    static let accentSoft  = dynamic(light: 0xEBF3FC, dark: 0x1F3550)
    static let accentText  = dynamic(light: 0x0F548C, dark: 0x9CCBFF)
    static let selection   = dynamic(light: 0xCFE4FA, dark: 0x234A73)
    static let hover       = dynamic(light: 0xF0F0F0, dark: 0x333333)
    static let good        = dynamic(light: 0x107C10, dark: 0x54B054)
    static let warn        = dynamic(light: 0xBC4B09, dark: 0xF7A35C)
    static let warnSoft    = dynamic(light: 0xFFF4CE, dark: 0x3D3214)
    static let warnBorder  = dynamic(light: 0xF2D58A, dark: 0x6B5520)
    static let warnText    = dynamic(light: 0x5C3D00, dark: 0xF6DFA0)
    static let neutralSoft = dynamic(light: 0xF0F0F0, dark: 0x2E2E2E)
    static let neutralText = dynamic(light: 0x616161, dark: 0xADADAD)
    static let muted       = dynamic(light: 0x9E9E9E, dark: 0x707070)
    static let ribbon      = dynamic(light: 0xF5F5F5, dark: 0x2B2B2B)
    static let pane        = dynamic(light: 0xFAFAFA, dark: 0x242424)
    static let canvas      = dynamic(light: 0xFFFFFF, dark: 0x1F1F1F)
    static let card        = dynamic(light: 0xFFFFFF, dark: 0x1F1F1F)
    static let line        = dynamic(light: 0xE0E0E0, dark: 0x3A3A3A)

    /// Dempede farger til navnebobler, valgt ut fra navnet så samme person alltid får samme farge.
    static let avatarColors: [UInt32] = [0x4F6BED, 0x0B6A0B, 0xC239B3, 0x8764B8, 0x038387, 0xCA5010, 0x986F0B, 0x00727A]

    static func avatarColor(for name: String) -> Color {
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Color(nsColor: NSColor(hex: avatarColors[sum % avatarColors.count]))
    }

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
            Circle().fill(suspicious ? Theme.warn : Theme.avatarColor(for: name))
            if suspicious {
                Image(systemName: "exclamationmark")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundColor(.white)
            } else {
                Text(Self.initials(name))
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundColor(.white)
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
