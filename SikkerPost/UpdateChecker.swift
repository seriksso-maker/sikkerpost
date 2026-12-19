import AppKit
import Foundation

/// Ser etter nye versjoner på GitHub og starter oppdateringen med ett klikk.
///
/// Selve utbyttingen gjøres av hjelpeprogrammet «SentIQUpdater» inne i appen,
/// fordi SentIQ kjører i sandkassen og ikke kan endre seg selv.
@MainActor
final class UpdateChecker: ObservableObject {
    static let versionURL = URL(string: "https://github.com/seriksso-maker/sikkerpost/releases/download/siste/versjon.txt")!

    /// Byggenummeret til en nyere versjon, hvis det finnes en.
    @Published var availableBuild: Int?
    @Published var isChecking = false
    @Published var showUpdatePrompt = false
    @Published var message: String?

    private var lastAutomaticCheck: Date?

    var currentBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    }

    var currentVersionText: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        return "\(v) (\(currentBuild))"
    }

    /// `manual`: brukeren valgte «Se etter oppdateringer» og skal alltid få et svar.
    func check(manual: Bool) async {
        if !manual {
            if let last = lastAutomaticCheck, Date().timeIntervalSince(last) < 6 * 3600 { return }
            lastAutomaticCheck = Date()
        }
        isChecking = true
        defer { isChecking = false }
        do {
            let request = URLRequest(url: Self.versionURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let text = String(data: data.prefix(32), encoding: .utf8),
                  let latest = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw URLError(.badServerResponse)
            }
            if latest > currentBuild {
                availableBuild = latest
                if manual { showUpdatePrompt = true }
            } else {
                availableBuild = nil
                if manual { message = "Du har nyeste versjon av SentIQ (\(currentVersionText))." }
            }
        } catch {
            if manual { message = "Kunne ikke se etter oppdateringer. Sjekk internettforbindelsen og prøv igjen." }
        }
    }

    /// Starter hjelpeprogrammet og lukker appen. Hjelpeprogrammet åpner den nye versjonen etterpå.
    func installUpdate() {
        launchHelper(extraArguments: [])
    }

    // MARK: - Navnebytte fra SENTIQ/MailPulse (og eldre SMail/SikkerPost) til SentIQ

    /// Navnene appen har hatt før. Ligger den fortsatt under et av dem, tilbyr vi å gi den nytt navn.
    static let oldAppNames = ["SENTIQ.app", "MailPulse.app", "SMail.app", "SikkerPost.app"]

    @Published var showRenamePrompt = false

    /// Ligger appen fortsatt som f.eks. «MailPulse.app» på disken (etter oppdatering fra en eldre versjon)?
    var needsRename: Bool {
        let url = Bundle.main.bundleURL
        guard Self.oldAppNames.contains(url.lastPathComponent),
              !url.path.contains("/AppTranslocation/"),
              FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/Helpers/SentIQUpdater.app").path)
        else { return false }
        // Mac-disker skiller ikke store/små bokstaver, og macOS kan starte appen med den gamle skrivemåten
        // («SENTIQ.app») selv etter at mappen heter «SentIQ.app». Se på det faktiske navnet på disken.
        if url.lastPathComponent.lowercased() == "sentiq.app",
           let names = try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path),
           names.contains("SentIQ.app") {
            return false
        }
        // Spør høyst én gang per versjon, så appen aldri kan havne i en løkke med omstarter.
        return UserDefaults.standard.integer(forKey: Self.renameAskedKey) != currentBuild
    }

    private static let renameAskedKey = "renameAsked.v1"

    func checkRename() {
        guard needsRename else { return }
        UserDefaults.standard.set(currentBuild, forKey: Self.renameAskedKey)
        showRenamePrompt = true
    }

    /// Lar hjelpeprogrammet gi programfilen nytt navn (SentIQ.app) og starte appen på nytt.
    func finishRename() {
        launchHelper(extraArguments: ["--gi-nytt-navn"])
    }

    private func launchHelper(extraArguments: [String]) {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/SentIQUpdater.app")
        guard FileManager.default.fileExists(atPath: helper.path) else {
            message = "Fant ikke oppdateringsprogrammet. Last ned SentIQ på nytt fra nedlastingssiden."
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.arguments = [Bundle.main.bundleURL.path, String(ProcessInfo.processInfo.processIdentifier)] + extraArguments
        config.createsNewApplicationInstance = true
        config.activates = true
        NSWorkspace.shared.openApplication(at: helper, configuration: config) { _, error in
            DispatchQueue.main.async {
                if let error {
                    self.message = "Kunne ikke starte oppdateringsprogrammet: \(error.localizedDescription)"
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }
}
