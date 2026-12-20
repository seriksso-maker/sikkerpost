import AppKit
import Quartz
import UniformTypeIdentifiers

/// Åpner vedlegg direkte (med appen macOS bruker for filtypen) eller i Hurtigvisning.
/// Filen legges i appens egen midlertidige mappe med karantenemerke, så Gatekeeper
/// sjekker den før den kjøres. Programmer og skript krever at du bekrefter først.
enum AttachmentOpener {
    private static var cleaned = false

    /// Mappe for midlertidige vedlegg. Tømmes første gang den brukes etter oppstart.
    private static var folder: URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SentIQ-vedlegg", isDirectory: true)
        if !cleaned {
            try? FileManager.default.removeItem(at: url)
            cleaned = true
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Skriver vedlegget til en egen undermappe og merker filen som lastet ned fra nettet.
    private static func tempFile(for a: Attachment) throws -> URL {
        let dir = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var url = dir.appendingPathComponent(AttachmentSaver.safeFilename(a.filename))
        try a.data.write(to: url, options: .atomic)
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineAgentNameKey as String: "SentIQ",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherAttachment as String
        ]
        try? url.setResourceValues(values)
        return url
    }

    /// Filtyper som kan kjøre kode på Mac-en.
    static func isRisky(_ a: Attachment) -> Bool {
        let ext = (AttachmentSaver.safeFilename(a.filename) as NSString).pathExtension.lowercased()
        let risky: Set<String> = ["app", "pkg", "mpkg", "dmg", "command", "tool", "sh", "zsh", "bash", "csh", "ksh", "fish",
                                  "py", "pl", "rb", "php", "scpt", "scptd", "applescript", "workflow", "wflow", "action",
                                  "terminal", "jar", "exe", "msi", "bat", "cmd", "com", "scr", "pif", "vbs", "vbe", "js", "jse",
                                  "wsf", "ps1", "hta", "lnk", "reg", "url", "docm", "dotm", "xlsm", "xltm", "xlam", "pptm", "ppam",
                                  "webloc", "inetloc", "fileloc", "iso", "img", "mobileconfig", "plugin", "kext", "prefpane",
                                  "saver", "osax", "appex", "shortcut", "dylib", "bundle", "service", "qlgenerator", "mdimporter",
                                  // Nettsider åpnes i nettleseren og er en vanlig måte å lage falske innloggingssider på.
                                  "html", "htm", "shtml", "xhtml", "xht", "mht", "mhtml", "svg"]
        if risky.contains(ext) { return true }
        if let t = UTType(filenameExtension: ext),
           t.conforms(to: .executable) || t.conforms(to: .application) || t.conforms(to: .script) {
            return true
        }
        return false
    }

    @MainActor static func open(_ a: Attachment) {
        if isRisky(a) {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "«\(AttachmentSaver.safeFilename(a.filename))» kan være farlig"
            alert.informativeText = "Programmer, skript, installasjonsprofiler og nettsider i vedlegg brukes ofte til å angripe Mac-en eller lure deg til å skrive inn passord. Åpne den bare hvis du venter filen og stoler helt på avsenderen."
            alert.addButton(withTitle: "Avbryt")
            alert.addButton(withTitle: "Åpne likevel")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        do {
            let url = try tempFile(for: a)
            if !NSWorkspace.shared.open(url) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        } catch {
            fail(error, a)
        }
    }

    // MARK: Hurtigvisning

    /// Viser vedlegget i et eget lite vindu med macOS sin Hurtigvisning (ingen annen app åpnes).
    @MainActor static func quickLook(_ a: Attachment) {
        do {
            let url = try tempFile(for: a)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
            window.title = a.filename
            window.isReleasedWhenClosed = false
            if let view = QLPreviewView(frame: window.contentLayoutRect, style: .normal) {
                view.autoresizingMask = [.width, .height]
                view.previewItem = url as NSURL
                window.contentView = view
            }
            window.center()
            window.makeKeyAndOrderFront(nil)
            openWindows.removeAll { !$0.isVisible }
            openWindows.append(window)
        } catch {
            fail(error, a)
        }
    }
    private static var openWindows: [NSWindow] = []

    @MainActor private static func fail(_ error: Error, _ a: Attachment) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Kunne ikke åpne «\(a.filename)»"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}
