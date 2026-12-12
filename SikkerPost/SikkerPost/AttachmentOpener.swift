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
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MailPulse-vedlegg", isDirectory: true)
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
            kLSQuarantineAgentNameKey as String: "MailPulse",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherAttachment as String
        ]
        try? url.setResourceValues(values)
        return url
    }

    /// Filtyper som kan kjøre kode på Mac-en.
    static func isRisky(_ a: Attachment) -> Bool {
        let ext = (a.filename as NSString).pathExtension.lowercased()
        let risky: Set<String> = ["app", "pkg", "mpkg", "dmg", "command", "tool", "sh", "zsh", "bash", "csh",
                                  "py", "pl", "rb", "scpt", "scptd", "applescript", "workflow", "action",
                                  "terminal", "jar", "exe", "msi", "bat", "cmd", "vbs", "js", "jse", "wsf",
                                  "docm", "xlsm", "pptm", "webloc", "inetloc", "fileloc", "iso", "img"]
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
            alert.messageText = "«\(a.filename)» kan være et program eller skript"
            alert.informativeText = "Slike filer kan gjøre skade på Mac-en. Åpne den bare hvis du venter filen og stoler helt på avsenderen."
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

    private final class Preview: NSObject, QLPreviewPanelDataSource {
        let url: URL
        init(_ url: URL) { self.url = url }
        func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 1 }
        func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { url as NSURL }
    }
    private static var current: Preview?

    @MainActor static func quickLook(_ a: Attachment) {
        do {
            let url = try tempFile(for: a)
            let source = Preview(url)
            current = source
            guard let panel = QLPreviewPanel.shared() else { return }
            panel.dataSource = source
            panel.reloadData()
            panel.makeKeyAndOrderFront(nil)
        } catch {
            fail(error, a)
        }
    }

    @MainActor private static func fail(_ error: Error, _ a: Attachment) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Kunne ikke åpne «\(a.filename)»"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}
