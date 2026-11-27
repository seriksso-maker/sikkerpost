import AppKit
import Foundation

// SikkerPost Oppdatering
//
// Et lite hjelpeprogram som ligger inne i SikkerPost.app. SikkerPost kjører i Apples sandkasse
// og får ikke lov til å bytte ut seg selv, så denne lille appen gjør det:
//   1. Laster ned siste versjon fra GitHub (kun HTTPS, fast adresse).
//   2. Sjekker at det virkelig er SikkerPost og at signaturen er hel.
//   3. Venter til SikkerPost er lukket, bytter ut appen og starter den igjen.
//
// Bruk: SikkerPostUpdater <sti til SikkerPost.app> <prosess-id til SikkerPost>

let downloadURL = URL(string: "https://github.com/seriksso-maker/sikkerpost/releases/download/siste/SikkerPost.zip")!
let releasePage = URL(string: "https://github.com/seriksso-maker/sikkerpost/releases/tag/siste")!
let expectedBundleID = "no.steinar.sikkerpost"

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
        window.title = "Oppdaterer SikkerPost"
        let content = NSView(frame: window.contentRect(forFrameRect: window.frame))
        label = NSTextField(labelWithString: "Laster ned ny versjon av SikkerPost …")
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
        var target = URL(fileURLWithPath: args.count > 1 ? args[1] : "/Applications/SikkerPost.app")
        // Startet fra et midlertidig, skrivebeskyttet sted (macOS «App Translocation")? Bruk Programmer-mappen.
        if target.path.contains("/AppTranslocation/") {
            target = URL(fileURLWithPath: "/Applications/SikkerPost.app")
        }
        let parentPID = args.count > 2 ? (pid_t(args[2]) ?? 0) : 0

        do {
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appendingPathComponent("SikkerPostOppdatering-\(UUID().uuidString)")
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: work) }

            let config = URLSessionConfiguration.ephemeral
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            let (downloaded, response) = try await URLSession(configuration: config).download(from: downloadURL)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw UpdateError(message: "Nedlastingen feilet. Sjekk internettforbindelsen og prøv igjen.")
            }
            let zip = work.appendingPathComponent("SikkerPost.zip")
            try fm.moveItem(at: downloaded, to: zip)

            setStatus("Pakker ut …")
            let unpacked = work.appendingPathComponent("ny")
            try runTool("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
            let newApp = unpacked.appendingPathComponent("SikkerPost.app")

            setStatus("Sjekker den nye versjonen …")
            guard let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist")),
                  info["CFBundleIdentifier"] as? String == expectedBundleID else {
                throw UpdateError(message: "Filen som ble lastet ned, er ikke SikkerPost. Oppdateringen ble stoppet.")
            }
            do {
                try runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path])
            } catch {
                throw UpdateError(message: "Den nye versjonen er skadet eller endret. Oppdateringen ble stoppet.")
            }
            try? runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])

            setStatus("Venter på at SikkerPost lukkes …")
            await waitForExit(parentPID)

            setStatus("Installerer …")
            if fm.fileExists(atPath: target.path) {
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

            setStatus("Starter SikkerPost …")
            _ = try await NSWorkspace.shared.openApplication(at: target, configuration: NSWorkspace.OpenConfiguration())
            NSApp.terminate(nil)
        } catch {
            fail(error.localizedDescription)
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
        alert.informativeText = message + "\n\nDu kan laste ned SikkerPost manuelt fra nedlastingssiden."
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
