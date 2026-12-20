import AppKit
import UniformTypeIdentifiers

/// Lagrer vedlegg fra mottatte e-poster. Appen kan bare skrive der du selv peker
/// i lagringsvinduet (sandkassens «user-selected read-write»). Filer som lagres
/// får macOS sitt karantenemerke, så Gatekeeper sjekker dem før de åpnes.
enum AttachmentSaver {

    /// Lar brukeren velge sted og navn for ett vedlegg.
    @MainActor static func save(_ attachment: Attachment) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeFilename(attachment.filename)
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.message = "Lagre vedlegget «\(attachment.filename)»"
        panel.prompt = "Lagre"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try attachment.data.write(to: url, options: .atomic)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            show(error, filename: attachment.filename)
        }
    }

    /// Lar brukeren velge en mappe og lagrer alle vedleggene der.
    /// Finnes en fil med samme navn fra før, får den nye et tall bak navnet.
    @MainActor static func saveAll(_ attachments: [Attachment]) {
        guard !attachments.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.message = "Velg mappen der de \(attachments.count) vedleggene skal lagres"
        panel.prompt = "Lagre alle her"
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        var saved: [URL] = []
        for a in attachments {
            let url = uniqueURL(in: folder, for: safeFilename(a.filename))
            do {
                try a.data.write(to: url, options: .withoutOverwriting)
                saved.append(url)
            } catch {
                show(error, filename: a.filename)
            }
        }
        if !saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(saved) }
    }

    /// Filnavnet kommer fra avsenderen: fjern mappeskille, styretegn og skjulte punktum-navn.
    static func safeFilename(_ name: String) -> String {
        var s = name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Unicode-tegn som snur tekstretningen kan skjule den egentlige filtypen («faktura‮fdp.exe»).
        s.unicodeScalars.removeAll { (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) }
        while s.hasPrefix(".") { s.removeFirst() }
        if s.isEmpty { s = "vedlegg" }
        if s.utf8.count > 200 {
            let ext = (s as NSString).pathExtension
            let base = String((s as NSString).deletingPathExtension.prefix(150))
            s = ext.isEmpty ? base : "\(base).\(ext.prefix(20))"
        }
        return s
    }

    private static func uniqueURL(in folder: URL, for name: String) -> URL {
        let fm = FileManager.default
        var url = folder.appendingPathComponent(name)
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        repeat {
            url = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        } while fm.fileExists(atPath: url.path)
        return url
    }

    @MainActor private static func show(_ error: Error, filename: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Kunne ikke lagre «\(filename)»"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    /// Ikon som passer filtypen (pdf, bilde, regneark osv.).
    static func icon(for a: Attachment) -> String {
        let ext = (a.filename as NSString).pathExtension.lowercased()
        let type = UTType(filenameExtension: ext) ?? UTType(mimeType: a.mimeType)
        guard let type else { return "doc" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .audio) { return "waveform" }
        if type.conforms(to: .movie) { return "film" }
        if type.conforms(to: .archive) { return "doc.zipper" }
        if type.conforms(to: .spreadsheet) { return "tablecells" }
        if type.conforms(to: .presentation) { return "rectangle.on.rectangle" }
        if type.conforms(to: .emailMessage) { return "envelope" }
        if type.conforms(to: .text) { return "doc.text" }
        return "doc"
    }
}
