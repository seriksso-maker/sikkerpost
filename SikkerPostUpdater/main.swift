import AppKit
import Foundation

// SentIQ Oppdatering
//
// Et lite hjelpeprogram som ligger inne i SentIQ.app. SentIQ kjører i Apples sandkasse
// og får ikke lov til å bytte ut seg selv, så denne lille appen gjør det:
//   1. Laster ned siste versjon fra GitHub (kun HTTPS, fast adresse).
//   2. Sjekker at det virkelig er SentIQ, at signaturen er hel og at den er laget med SentIQ sitt eget sertifikat.
//   3. Venter til SentIQ er lukket, bytter ut appen og starter den igjen.
//
// Bruk: SentIQUpdater <sti til appen> <prosess-id til appen> [--gi-nytt-navn]
//
// SentIQ het tidligere MailPulse, SMail og SikkerPost. Appen installeres alltid som
// «SentIQ.app» i samme mappe, og en gammel «SENTIQ.app», «MailPulse.app», «SMail.app» eller «SikkerPost.app» fjernes.
// NB: Mac-disker skiller vanligvis ikke mellom store og små bokstaver, så «SENTIQ.app» og «SentIQ.app»
// er samme mappe der. Da må navnet byttes via et midlertidig navn, ellers sletter vi appen selv.
// Bundle-ID og nøkkelring er de samme som før, så kontoer og passord beholdes.

let downloadURL = URL(string: "https://github.com/seriksso-maker/sikkerpost/releases/download/siste/SentIQ-Mac.zip")!
let releasePage = URL(string: "https://github.com/seriksso-maker/sikkerpost/releases/tag/siste")!
let expectedBundleID = "no.steinar.sikkerpost"
/// Den nye versjonen må være signert med SentIQ sitt faste sertifikat (SHA-1 4F79…5570), ikke bare «en eller annen»
/// gyldig signatur. Ellers kunne den som fikk lurt inn en falsk fil på nedlastingssiden, signert den selv.
let requiredSignature = "identifier \"no.steinar.sikkerpost\" and certificate root = H\"4f7976524e82dac726180a56eb157d33c6c87570\""
let oldAppNames = ["SENTIQ.app", "MailPulse.app", "SMail.app", "SikkerPost.app"]

struct UpdateError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class Updater: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var label: NSTextField!
    private var progress: NSProgressIndicator!

    nonisolated override init() {
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildWindow()
        Task { await run() }
    }

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 110),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Oppdaterer SentIQ"
        let content = NSView(frame: window.contentRect(forFrameRect: window.frame))
        label = NSTextField(labelWithString: "Laster ned ny versjon av SentIQ …")
        progress = NSProgressIndicator()

        label.frame = NSRect(x: 24, y: 62, width: 332, height: 20)
        label.font = .systemFont(ofSize: 13)
        content.addSubview(label)

        progress.frame = NSRect(x: 24, y: 30, width: 332, height: 20)
        progress.style = .bar
        progress.isIndeterminate = true
        progress.startAnimation(nil)
        content.addSubview(progress)

        window.contentView = content
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func setStatus(_ text: String) {
        label.stringValue = text
    }

    private func run() async {
        let args = CommandLine.arguments
        var current = URL(fileURLWithPath: args.count > 1 ? args[1] : "/Applications/SentIQ.app")
        // Startet fra et midlertidig, skrivebeskyttet sted (macOS «App Translocation»)? Bruk Programmer-mappen.
        if current.path.contains("/AppTranslocation/") {
            current = URL(fileURLWithPath: "/Applications/SentIQ.app")
            for old in oldAppNames where !FileManager.default.fileExists(atPath: current.path) {
                let candidate = URL(fileURLWithPath: "/Applications").appendingPathComponent(old)
                if FileManager.default.fileExists(atPath: candidate.path) { current = candidate; break }
            }
        }
        // Appen skal alltid hete SentIQ.app, i samme mappe som før.
        let target = current.deletingLastPathComponent().appendingPathComponent("SentIQ.app")
        let parentPID = args.count > 2 ? (pid_t(args[2]) ?? 0) : 0

        if args.contains("--gi-nytt-navn") {
            await renameOnly(from: current, to: target, parentPID: parentPID)
            return
        }

        do {
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appendingPathComponent("SentIQOppdatering-\(UUID().uuidString)")
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: work) }

            let config = URLSessionConfiguration.ephemeral
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            let (downloaded, response) = try await URLSession(configuration: config).download(from: downloadURL)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw UpdateError(message: "Nedlastingen feilet. Sjekk internettforbindelsen og prøv igjen.")
            }
            let zip = work.appendingPathComponent("SentIQ.zip")
            try fm.moveItem(at: downloaded, to: zip)

            setStatus("Pakker ut …")
            let unpacked = work.appendingPathComponent("ny")
            try runTool("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
            let newApp = unpacked.appendingPathComponent("SentIQ.app")

            setStatus("Sjekker den nye versjonen …")
            guard let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist")),
                  info["CFBundleIdentifier"] as? String == expectedBundleID else {
                throw UpdateError(message: "Filen som ble lastet ned, er ikke SentIQ. Oppdateringen ble stoppet.")
            }
            do {
                try runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=" + requiredSignature, newApp.path])
            } catch {
                throw UpdateError(message: "Den nye versjonen er skadet eller endret. Oppdateringen ble stoppet.")
            }
            try? runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])

            setStatus("Venter på at SentIQ lukkes …")
            await waitForExit(parentPID)

            setStatus("Installerer …")
            if current.path != target.path, sameIgnoringCase(current, target), fm.fileExists(atPath: current.path) {
                // «SENTIQ.app» → «SentIQ.app»: samme mappe på disken. Bytt innhold, og så bare skrivemåten.
                do {
                    _ = try fm.replaceItemAt(current, withItemAt: newApp)
                } catch {
                    try fm.removeItem(at: current)
                    try fm.copyItem(at: newApp, to: current)
                }
                try changeCase(from: current, to: target)
            } else if current.path != target.path, fm.fileExists(atPath: current.path) {
                // Gammel «MailPulse.app»/«SMail.app»/«SikkerPost.app»: legg den nye inn som SentIQ.app og fjern den gamle.
                if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                try fm.moveItem(at: newApp, to: target)
                try? fm.removeItem(at: current)
            } else if fm.fileExists(atPath: target.path) {
                do {
                    _ = try fm.replaceItemAt(target, withItemAt: newApp)
                } catch {
                    // Reserve: fjern den gamle og kopier inn den nye.
                    try fm.removeItem(at: target)
                    try fm.copyItem(at: newApp, to: target)
                }
            } else {
                try fm.moveItem(at: newApp, to: target)
            }

            setStatus("Starter SentIQ …")
            _ = try await NSWorkspace.shared.openApplication(at: target, configuration: NSWorkspace.OpenConfiguration())
            NSApp.terminate(nil)
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// Bare gi programfilen nytt navn (f.eks. MailPulse.app → SentIQ.app) og starte appen igjen.
    private func renameOnly(from current: URL, to target: URL, parentPID: pid_t) async {
        setStatus("Gir appen nytt navn: SentIQ …")
        progress.isIndeterminate = true
        await waitForExit(parentPID)
        do {
            let fm = FileManager.default
            if current.path != target.path, sameIgnoringCase(current, target) {
                try changeCase(from: current, to: target)
            } else if current.path != target.path {
                if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                try fm.moveItem(at: current, to: target)
            }
            setStatus("Starter SentIQ …")
            _ = try await NSWorkspace.shared.openApplication(at: target, configuration: NSWorkspace.OpenConfiguration())
            NSApp.terminate(nil)
        } catch {
            fail("Kunne ikke gi appen nytt navn (\(error.localizedDescription)). Du kan gi appen i Programmer nytt navn til «SentIQ» selv.")
        }
    }

    /// Samme sti hvis vi ser bort fra store/små bokstaver (f.eks. SENTIQ.app og SentIQ.app).
    private func sameIgnoringCase(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.path.lowercased() == b.standardizedFileURL.path.lowercased()
    }

    /// Endrer bare skrivemåten på navnet, via et midlertidig navn i samme mappe.
    private func changeCase(from current: URL, to target: URL) throws {
        let fm = FileManager.default
        let temp = current.deletingLastPathComponent().appendingPathComponent("SentIQ-navnebytte-\(UUID().uuidString).app")
        try fm.moveItem(at: current, to: temp)
        do {
            try fm.moveItem(at: temp, to: target)
        } catch {
            try? fm.moveItem(at: temp, to: current)   // legg den tilbake under det gamle navnet
            throw error
        }
    }

    private func waitForExit(_ pid: pid_t) async {
        guard pid > 0 else { return }
        for _ in 0..<150 {   // inntil 30 sekunder
            if kill(pid, 0) != 0 { return }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    private func runTool(_ path: String, _ arguments: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw UpdateError(message: "Noe gikk galt under oppdateringen (\((path as NSString).lastPathComponent)).")
        }
    }

    private func fail(_ message: String) {
        progress.stopAnimation(nil)
        window.orderOut(nil)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Oppdateringen ble ikke fullført"
        alert.informativeText = message + "\n\nDu kan laste ned SentIQ manuelt fra nedlastingssiden."
        alert.addButton(withTitle: "Åpne nedlastingssiden")
        alert.addButton(withTitle: "Lukk")
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(releasePage)
        }
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = Updater()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
