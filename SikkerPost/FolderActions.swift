import SwiftUI
import AppKit

// MARK: - Handlinger på hele mapper (høyreklikk i sidepanelet)

extension MailStore {
    /// Skilletegnet mellom mappe og undermappe på denne serveren («/» hos Gmail, ofte «.» ellers).
    var folderDelimiter: String {
        if folders.contains(where: { $0.path.contains("/") }) { return "/" }
        if folders.contains(where: { $0.path.contains(".") && $0.kind == .other }) { return "." }
        return "/"
    }

    /// Merker alle uleste e-poster i mappen som lest.
    func markAllRead(in folder: MailFolder) async {
        let ok = await withClient { client in
            let unseen = try await client.searchUIDs(folder.path, terms: [IMAPClient.SearchTerm(key: "UNSEEN")])
            try await client.setFlag("\\Seen", on: true, uids: unseen, in: folder.path)
        }
        if ok, !unified, folder == selectedFolder {
            for i in messages.indices { messages[i].seen = true }
        }
    }

    /// Sletter alt i søppelpost eller papirkurv for godt.
    func emptyFolder(_ folder: MailFolder) async {
        let ok = await withClient { client in
            let all = try await client.searchUIDs(folder.path, terms: [])
            try await client.expunge(uids: all, in: folder.path)
        }
        if ok, !unified, folder == selectedFolder {
            messages.removeAll()
            selection = []
            selectedUID = nil
            currentMessage = nil
        }
    }

    /// Lager en ny mappe, eventuelt som undermappe.
    func createFolder(named name: String, under parent: MailFolder?) async {
        let encoded = MailFolder.encodeModifiedUTF7(name)
        let path = parent.map { $0.path + folderDelimiter + encoded } ?? encoded
        if await withClient({ try await $0.createFolder(path) }) { await refresh() }
    }

    /// Gir mappen nytt navn (beholder plasseringen).
    func renameFolder(_ folder: MailFolder, to name: String) async {
        let d = folderDelimiter
        var parts = folder.path.components(separatedBy: d)
        parts[parts.count - 1] = MailFolder.encodeModifiedUTF7(name)
        let newPath = parts.joined(separator: d)
        guard newPath != folder.path else { return }
        if await withClient({ try await $0.renameFolder(folder.path, to: newPath) }) {
            if folder == selectedFolder { await select(folder: .inbox) }
            await refresh()
        }
    }

    /// Sletter mappen på serveren.
    func deleteFolder(_ folder: MailFolder) async {
        if await withClient({ try await $0.deleteFolder(folder.path) }) {
            if folder == selectedFolder { await select(folder: .inbox) }
            await refresh()
        }
    }
}

/// Små AppKit-dialoger for navn og bekreftelse.
enum FolderDialogs {
    static func askName(title: String, message: String, initial: String = "", button: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Avbryt")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    static func confirm(title: String, message: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Avbryt")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// Høyreklikkmenyen på en mappe i sidepanelet.
struct FolderContextMenu: View {
    @EnvironmentObject var store: MailStore
    let folder: MailFolder
    /// Mappen tilhører kontoen som vises nå (bare da kan vi endre den).
    let active: Bool
    let openFolder: () -> Void

    private var special: Bool { folder.kind != .other }

    var body: some View {
        Button("Åpne") { openFolder() }
        if active {
            Button("Hent ny post") { Task { await store.refresh() } }
            Button("Merk alle som lest") { Task { await store.markAllRead(in: folder) } }
            if folder.kind == .junk || folder.kind == .trash {
                Button(folder.kind == .junk ? "Tøm søppelpost …" : "Tøm papirkurven …") {
                    if FolderDialogs.confirm(title: "Slette alt i «\(folder.displayName)» for godt?",
                                             message: "Dette kan ikke angres.", button: "Tøm") {
                        Task { await store.emptyFolder(folder) }
                    }
                }
            }
            Divider()
            Button("Ny undermappe …") {
                if let name = FolderDialogs.askName(title: "Ny undermappe i «\(folder.displayName)»",
                                                    message: "Skriv navnet på mappen.", button: "Lag mappe") {
                    Task { await store.createFolder(named: name, under: folder) }
                }
            }
            Button("Ny mappe …") {
                if let name = FolderDialogs.askName(title: "Ny mappe", message: "Skriv navnet på mappen.", button: "Lag mappe") {
                    Task { await store.createFolder(named: name, under: nil) }
                }
            }
            if !special {
                Button("Gi nytt navn …") {
                    let current = folder.displayName.components(separatedBy: store.folderDelimiter).last ?? folder.displayName
                    if let name = FolderDialogs.askName(title: "Gi nytt navn", message: "Nytt navn på «\(folder.displayName)»:",
                                                        initial: current, button: "Gi nytt navn") {
                        Task { await store.renameFolder(folder, to: name) }
                    }
                }
                Button("Slett mappen …") {
                    if FolderDialogs.confirm(title: "Slette mappen «\(folder.displayName)»?",
                                             message: "Mappen og all e-post i den slettes på serveren. Dette kan ikke angres.",
                                             button: "Slett") {
                        Task { await store.deleteFolder(folder) }
                    }
                }
            }
            Divider()
            Button("Kopier mappenavnet") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(folder.displayName, forType: .string)
            }
        }
    }
}
