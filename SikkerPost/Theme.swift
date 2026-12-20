import SwiftUI
import AppKit

/// Farger og små byggeklosser for utseendet «Trygghet først».
/// Alle farger har en lys og en mørk variant som følger Macens innstilling.
enum Theme {
    // Lyst og luftig: hvitt arbeidsområde, varmt lysegrått sidepanel, blå og mintgrønn aksent.
    static let accent = designed(light: 0x2563EB, dark: 0x60A5FA, skog: (0x15803D, 0x4ADE80), sand: (0xC2410C, 0xFB923C), natt: (0x6D28D9, 0xA78BFA), outlook: (0x0F6CBD, 0x479EF5), glod: 0xF59E0B, sentiq: (0x1E9E57, 0x4ADE80))
    static let accentSoft = designed(light: 0xE8F1FD, dark: 0x1E3354, skog: (0xE3F3E8, 0x173A24), sand: (0xFBEADB, 0x45301D), natt: (0xEDE7FB, 0x2E2450), outlook: (0xEBF3FC, 0x1B3A5C), glod: 0x3A2A0E, sentiq: (0xE4F6EB, 0x173A2A))
    static let accentText = designed(light: 0x1D4ED8, dark: 0x9CC3FF, skog: (0x166534, 0x86EFAC), sand: (0x9A3412, 0xFDBA74), natt: (0x5B21B6, 0xC4B5FD), outlook: (0x0F548C, 0x8CC2FA), glod: 0xFBBF24, sentiq: (0x15803D, 0x86EFAC))
    static let mint        = dynamic(light: 0x0F8A5F, dark: 0x4ADE9F)
    static let mintSoft    = dynamic(light: 0xE3F6EE, dark: 0x163A2C)
    static let selection = designed(light: 0xE3EDFB, dark: 0x263C5C, skog: (0xDDF0E3, 0x1E4A2E), sand: (0xF6E3D0, 0x4A3322), natt: (0xE7E0FA, 0x342A5C), outlook: (0xCFE4FA, 0x24456B), glod: 0x2B2214, sentiq: (0xE6F6EC, 0x1C3A33))
    static let hover = designed(light: 0xF2F2F0, dark: 0x2C2C2C, skog: (0xEEF3EF, 0x29312B), sand: (0xF3ECDF, 0x332E27), natt: (0xF1F0F7, 0x25252F), outlook: (0xEDEBE9, 0x333333), glod: 0x1E1F23, sentiq: (0xF1F4F8, 0x1C2A44))
    static let good        = dynamic(light: 0x15803D, dark: 0x4ADE80)
    static let warn        = dynamic(light: 0xC2410C, dark: 0xFB923C)
    static let warnSoft    = dynamic(light: 0xFFF5DB, dark: 0x3D3214)
    static let warnBorder  = dynamic(light: 0xF2D58A, dark: 0x6B5520)
    static let warnText    = dynamic(light: 0x5C3D00, dark: 0xF6DFA0)
    static let neutralText = dynamic(light: 0x6B6B6B, dark: 0xA8A8A8)
    static let muted       = dynamic(light: 0xA3A3A3, dark: 0x707070)
    static let ribbon      = dynamic(light: 0xFFFFFF, dark: 0x1E1E1E)
    static let ribbonRow = designed(light: 0xFBFBFC, dark: 0x222224, skog: (0xF7FAF8, 0x1F2622), sand: (0xFAF6EE, 0x26221D), natt: (0xFAF9FD, 0x1A1A22), outlook: (0xFAF9F8, 0x242424), glod: 0x141518, sentiq: (0xFFFFFF, 0x111C33))
    static let pane = designed(light: 0xF7F7F5, dark: 0x232323, skog: (0xF2F6F3, 0x1F2622), sand: (0xF6F1E7, 0x2A2620), natt: (0xF5F4FA, 0x1A1A22), outlook: (0xF5F5F5, 0x1F1F1F), glod: 0x111215, sentiq: (0xF3F5F9, 0x0F182C))
    static let canvas = designed(light: 0xFFFFFF, dark: 0x1E1E1E, skog: (0xFFFFFF, 0x1B201D), sand: (0xFFFDF8, 0x221F1B), natt: (0xFFFFFF, 0x15151B), outlook: (0xFFFFFF, 0x292929), glod: 0x0D0E10, sentiq: (0xFFFFFF, 0x131E35))
    static let card = designed(light: 0xFFFFFF, dark: 0x262626, skog: (0xFFFFFF, 0x232A25), sand: (0xFFFDF8, 0x2A2621), natt: (0xFFFFFF, 0x1E1E26), outlook: (0xFFFFFF, 0x2E2E2E), glod: 0x18191C, sentiq: (0xFFFFFF, 0x18253F))
    static let line = designed(light: 0xE7E7E4, dark: 0x383838, skog: (0xDFE7E1, 0x34403A), sand: (0xE8DFCD, 0x423B32), natt: (0xE4E2EE, 0x2F2F3A), outlook: (0xE1DFDD, 0x3B3B3B), glod: 0x2A2B30, sentiq: (0xE5E9F0, 0x263553))
    static let field       = dynamic(light: 0xFFFFFF, dark: 0x2A2A2A)

    // Utseendet «SentIQ»: marineblått sidepanel (samme i lys og mørk modus).
    static let navy         = Color(nsColor: NSColor(hex: 0x0E1A33))
    static let navyRaised   = Color(nsColor: NSColor(hex: 0x1C2C4D))
    static let navyHover    = Color.white.opacity(0.06)
    static let navyText     = Color.white
    static let navyMuted    = Color(nsColor: NSColor(hex: 0x8E9BB5))
    static let navyIcon     = Color(nsColor: NSColor(hex: 0xC3CCDD))
    static let navyBadge    = Color.white.opacity(0.14)
    static let sentiqGreen  = Color(nsColor: NSColor(hex: 0x34C46A))
    static let sentiqGreenDark = Color(nsColor: NSColor(hex: 0x22A355))
    /// Lys fiolett bakgrunn for AI-kortet («SentIQ Intelligence»).
    static let aiSoft = dynamic(light: 0xF1EEFE, dark: 0x262342)
    static let aiAccent = dynamic(light: 0x7C3AED, dark: 0xA78BFA)

    /// Klare farger til navnebobler, valgt ut fra navnet så samme person alltid får samme farge.
    static let avatarColors: [UInt32] = [0xC026D3, 0x4F46E5, 0x0284C7, 0x059669, 0xD97706, 0xDC2626, 0x7C3AED, 0x0D9488]

    /// Fargen på mappeikonet i sidepanelet.
    static func folderColor(_ kind: MailFolder.Kind) -> Color {
        switch kind {
        case .inbox: return accent
        case .drafts: return dynamic(light: 0x64748B, dark: 0x94A3B8)
        case .sent: return dynamic(light: 0x0284C7, dark: 0x38BDF8)
        case .flagged: return dynamic(light: 0xD97706, dark: 0xFBBF24)
        case .archive: return dynamic(light: 0x0D9488, dark: 0x2DD4BF)
        case .junk: return dynamic(light: 0xEA580C, dark: 0xFB923C)
        case .trash: return dynamic(light: 0xDC2626, dark: 0xF87171)
        case .other: return dynamic(light: 0x7C3AED, dark: 0xA78BFA)
        }
    }

    static func avatarColor(for name: String) -> Color {
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Color(nsColor: NSColor(hex: avatarColors[sum % avatarColors.count]))
    }

    /// Farge som også følger utseendet brukeren har valgt (Skog, Sand og Natt har egne farger).
    static func designed(light: UInt32, dark: UInt32,
                         skog: (UInt32, UInt32), sand: (UInt32, UInt32), natt: (UInt32, UInt32),
                         outlook: (UInt32, UInt32), glod: UInt32? = nil,
                         sentiq: (UInt32, UInt32)? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let pair: (UInt32, UInt32)
            switch AppDesign.current {
            case .skog: pair = skog
            case .sand: pair = sand
            case .natt: pair = natt
            case .outlook: pair = outlook
            case .glod: pair = (glod ?? dark, glod ?? dark)
            case .sentiq: pair = sentiq ?? (light, dark)
            default: pair = (light, dark)
            }
            return NSColor(hex: isDark ? pair.1 : pair.0)
        })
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
