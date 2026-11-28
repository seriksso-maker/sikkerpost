import SwiftUI
import AppKit

/// Håndtering av e-post i lista: velge flere, merke lest/ulest, stjerne, flytte, slette.
extension MailStore {

    // MARK: - Valg

    /// E-postene en handling gjelder: alle valgte (i listerekkefølge), ellers den som vises.
    var actionUIDs: [UInt32] {
        if selection.count > 1 {
            return visibleMessages.map(\.uid).filter { selection.contains($0) }
        }
        return selectedUID.map { [$0] } ?? []
    }

    /// Høyreklikk eller dra på en rad: gjelder alle valgte hvis raden er blant dem, ellers bare raden.
    func targets(forRow uid: UInt32) -> [UInt32] {
        selection.count > 1 && selection.contains(uid) ? actionUIDs : [uid]
    }

    /// Klikk på en rad. ⌘ legger til/fjerner, ⇧ velger et område.
    func click(_ uid: UInt32) {
        let mods = NSEvent.modifierFlags
        if mods.contains(.command) {
            if selection.contains(uid) {
                guard selection.count > 1 else { return }
                selection.remove(uid)
                if selection.count == 1, let only = selection.first { selectedUID = only }
            } else {
                selection.insert(uid)
            }
        } else if mods.contains(.shift), let anchor = selectedUID {
            let list = visibleMessages.map(\.uid)
            guard let a = list.firstIndex(of: anchor), let b = list.firstIndex(of: uid) else {
                selectedUID = uid
                return
            }
            selection = Set(list[min(a, b)...max(a, b)])
        } else {
            selection = [uid]
            selectedUID = uid
        }
    }

    func selectAll() {
        let all = visibleMessages.map(\.uid)
        guard !all.isEmpty else { return }
        if selectedUID == nil || !all.contains(selectedUID!) { selectedUID = all.first }
        selection = Set(all)
    }

    func message(_ uid: UInt32) -> MessageSummary? { messages.first { $0.uid == uid } }

    /// Er minst én av e-postene ulest? Da blir knappen «Merk som lest», ellers «Merk som ulest».
    func anyUnread(_ uids: [UInt32]) -> Bool { uids.contains { message($0)?.seen == false } }
    func anyUnflagged(_ uids: [UInt32]) -> Bool { uids.contains { message($0)?.flagged == false } }

    // MARK: - Lest / ulest / stjerne

    func toggleSeen(uids: [UInt32]) async {
        await setSeen(anyUnread(uids), uids: uids)
    }

    func setSeen(_ seen: Bool, uids: [UInt32]) async {
        let changed = uids.filter { message($0).map { $0.seen != seen } ?? false }
        guard !changed.isEmpty else { return }
        let folder = selectedFolder
        let ok = await withClient { try await $0.setFlag("\\Seen", on: seen, uids: changed, in: folder.path) }
        guard ok, folder == selectedFolder else { return }
        for uid in changed {
            if let i = messages.firstIndex(where: { $0.uid == uid }) { messages[i].seen = seen }
        }
    }

    func toggleFlagged(uids: [UInt32]) async {
        await setFlagged(anyUnflagged(uids), uids: uids)
    }

    func setFlagged(_ flagged: Bool, uids: [UInt32]) async {
        let changed = uids.filter { message($0).map { $0.flagged != flagged } ?? false }
        guard !changed.isEmpty else { return }
        let folder = selectedFolder
        let ok = await withClient { try await $0.setFlag("\\Flagged", on: flagged, uids: changed, in: folder.path) }
        guard ok, folder == selectedFolder else { return }
        for uid in changed {
            if let i = messages.firstIndex(where: { $0.uid == uid }) { messages[i].flagged = flagged }
        }
    }

    // MARK: - Flytte og slette

    func delete(uids: [UInt32]) async {
        guard !uids.isEmpty else { return }
        guard selectedFolder.kind != .trash else {
            errorMessage = "E-posten ligger allerede i «Slettede elementer». Den slettes for godt av Gmail etter 30 dager."
            return
        }
        guard let trash = folder(.trash) else {
            errorMessage = "Fant ingen mappe for slettede elementer på serveren."
            return
        }
        await move(uids: uids, to: trash)
    }

    func archive(uids: [UInt32]) async {
        guard let archive = folder(.archive) else {
            errorMessage = "Fant ingen arkivmappe på serveren."
            return
        }
        await move(uids: uids, to: archive)
    }

    func moveToJunk(uids: [UInt32]) async {
        guard let junk = folder(.junk) else {
            errorMessage = "Fant ingen søppelpost-mappe på serveren."
            return
        }
        await move(uids: uids, to: junk)
    }

    /// Flytter e-poster fra mappen som vises nå, og velger neste e-post i lista.
    func move(uids: [UInt32], to target: MailFolder) async {
        guard !uids.isEmpty, target != selectedFolder else { return }
        let source = selectedFolder
        let ok = await withClient { try await $0.move(uids: uids, from: source.path, to: target.path) }
        guard ok, source == selectedFolder else { return }

        let removed = Set(uids)
        let list = visibleMessages.map(\.uid)
        let keepCurrent = selectedUID.map { !removed.contains($0) } ?? false
        var next: UInt32?
        if !keepCurrent, let last = list.lastIndex(where: { removed.contains($0) }) {
            next = list[(last + 1)...].first { !removed.contains($0) }
                ?? list[..<last].last { !removed.contains($0) }
        }
        messages.removeAll { removed.contains($0.uid) }
        selection.subtract(removed)
        if !keepCurrent {
            currentMessage = nil
            selectedUID = next
        }
    }

    /// E-poster dratt fra lista og sluppet på en mappe.
    func handleDrop(_ payload: String, on target: MailFolder) async {
        guard let decoded = Self.decodeDrag(payload),
              decoded.0 == selectedFolder.path, target != selectedFolder else { return }
        let uids = decoded.1
        if target.kind == .trash {
            await delete(uids: uids)
        } else {
            await move(uids: uids, to: target)
        }
    }

    static func encodeDrag(folder: MailFolder, uids: [UInt32]) -> String {
        "smail-uids\n\(folder.path)\n" + uids.map(String.init).joined(separator: ",")
    }

    static func decodeDrag(_ s: String) -> (String, [UInt32])? {
        let parts = s.components(separatedBy: "\n")
        guard parts.count == 3, parts[0] == "smail-uids" else { return nil }
        let uids = parts[2].split(separator: ",").compactMap { UInt32($0) }
        return uids.isEmpty ? nil : (parts[1], uids)
    }

    // MARK: - Felles

    /// Kobler til, gjør jobben, oppdaterer antall uleste og kobler fra. Viser feilmelding ved feil.
    @discardableResult
    func withClient(_ work: (IMAPClient) async throws -> Void) async -> Bool {
        guard let account else { return false }
        do {
            let client = try await IMAPClient.connect(account: account, password: try password())
            do {
                try await work(client)
            } catch {
                await client.logout()
                throw error
            }
            await updateUnreadCounts(using: client)
            await client.logout()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// Antall uleste i hver mappe. Feiler én mappe, hoppes den bare over.
    func updateUnreadCounts(using client: IMAPClient) async {
        var counts: [String: Int] = [:]
        for f in folders {
            if let n = try? await client.unseenCount(f.path) { counts[f.path] = n }
        }
        unreadCounts = counts
        if let inbox = folders.first(where: { $0.kind == .inbox }), let n = counts[inbox.path] {
            inboxUnread = n
        }
    }
}

// MARK: - Tastatur: ⌘A og Slett-tasten i lista

/// ⌘A og Delete må ikke stjele tastene fra søkefeltet eller teksten i en e-post,
/// så de fanges bare når lista (ikke et tekstfelt) har fokus i hovedvinduet.
@MainActor
final class ListKeyMonitor {
    private var monitor: Any?

    func start(store: MailStore) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak store] event in
            MainActor.assumeIsolated {
                guard let store, ListKeyMonitor.listHasFocus() else { return event }
                let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
                if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "a" {
                    store.selectAll()
                    return nil
                }
                if mods.isEmpty, event.keyCode == 51 || event.keyCode == 117 {   // ⌫ og ⌦
                    guard !store.actionUIDs.isEmpty else { return event }
                    Task { await store.delete(uids: store.actionUIDs) }
                    return nil
                }
                return event
            }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private static func listHasFocus() -> Bool {
        guard let window = NSApp.keyWindow,
              window.sheetParent == nil, window.attachedSheet == nil,
              window.identifier?.rawValue != "smail.message" else { return false }
        guard let responder = window.firstResponder else { return true }
        if responder is NSText { return false }   // søkefelt og andre tekstfelt
        let name = String(describing: type(of: responder))
        if name.hasPrefix("WK") { return false }   // teksten i en e-post
        return true
    }
}
