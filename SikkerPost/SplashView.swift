import SwiftUI

/// Oppstartsbilde som vises et par sekunder når MailPulse åpnes: logo, versjon og utvikler.
struct SplashView: View {
    @State private var progress: CGFloat = 0.08

    static let developer = "Grøtbekklia AS"

    static var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Versjon \(version) (bygg \(build))"
    }

    var body: some View {
        let bottom = Color(nsColor: NSColor(hex: 0x001E62))
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            VStack(spacing: 0) {
                Image("Splash")
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(836.0 / 600.0, contentMode: .fit)
                    .frame(width: 418)
                VStack(spacing: 12) {
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18))
                        Capsule().fill(Color(nsColor: NSColor(hex: 0x0EA5FF)))
                            .frame(width: 240 * progress)
                    }
                    .frame(width: 240, height: 6)
                    Text(Self.versionText)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                    Text("Utviklet av: \(Self.developer)")
                        .font(.system(size: 12))
                        .foregroundColor(Color.white.opacity(0.75))
                }
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .frame(width: 418)
            .background(bottom)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.8)) { progress = 1 }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("MailPulse. \(Self.versionText). Utviklet av \(Self.developer).")
    }
}
