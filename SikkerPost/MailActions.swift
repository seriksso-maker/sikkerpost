import SwiftUI
import AppKit

/// Håndtering av e-post i lista: velge flere, merke lest/ulest, stjerne, flytte, slette.
extension MailStore {

    // MARK: - Valg

    /// E-postene en handling gjelder: alle valgte (i listerekkefølge), ellers den som vises.
    /// Med samtalevisning gjelder handlingen hele samtalen.
    var actionUIDs: [UInt32] {
        if selection.count > 1 {
            return expandThreads(visibleMessages.map(\.uid).filter { selection.contains($0) })
        }
        return expandThreads(selectedUID.map { [$0] } ?? [])
    }

    /// Høyreklikk eller dra på en rad: gjelder alle valgte hvis raden er blant dem, ellers bare raden.
    func targets(forRow uid: UInt32) -> [UInt32] {
        selection.count > 1 && selection.contains(uid) ? actionUIDs : expandThreads([uid])
    }

    /// Er raden valgt? (Med samtaler: er en av e-postene i samtalen valgt?)
    func isRowSelected(_ uid: UInt32) -> Bool {
        if selection.contains(uid) { return true }
        guard threadsEnabled, let sel = selectedUID, selection.count <= 1 else { return false }
        return rowUID(for: sel) == uid
    }

    /// E-postene gruppert per konto og mappe, med UID-ene på serveren.
    struct ServerGroup {
        let account: Account
        let folder: String
        var serverUIDs: [UInt32]
        var listUIDs: [UInt32]
    }

    func grouped(_ uids: [UInt32]) -> [ServerGroup] {
        var groups: [ServerGroup] = []
        for uid in uids {
            guard let loc = location(of: uid) else { continue }
            let (a, folder, serverUID) = loc
            if let i = groups.firstIndex(where: { $0.account.email == a.email && $0.folder == folder }) {
                groups[i].serverUIDs.append(serverUID)
                groups[i].listUIDs.append(uid)
            } else {
                groups.append(ServerGroup(account: a, folder: folder, serverUIDs: [serverUID], listUIDs: [uid]))
            }
        }
        return groups
    }

    /// Mappen av en bestemt type i en bestemt konto.
    func folder(_ kind: MailFolder.Kind, for a: Account) -> MailFolder? {
        let list = a.email == account?.email ? folders : (folderCache[a.email] ?? [])
        return list.first { $0.kind == kind }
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

    func message(_ uid: UInt32) -> MessageSummary? {
        guard let i = messageIndex[uid], i < messages.count, messages[i].uid == uid else { return nil }
        return messages[i]
    }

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
        let wasUnified = unified
        var done: [UInt32] = []
        for g in grouped(changed) {
            if await withClient(g.account, { try await $0.setFlag("\\Seen", on: seen, uids: g.serverUIDs, in: g.folder) }) {
                done += g.listUIDs
            }
        }
        guard folder == selectedFolder, wasUnified == unified else { return }
        for uid in done {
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
        let wasUnified = unified
        var done: [UInt32] = []
        for g in grouped(changed) {
            if await withClient(g.account, { try await $0.setFlag("\\Flagged", on: flagged, uids: g.serverUIDs, in: g.folder) }) {
                done += g.listUIDs
            }
        }
        guard folder == selectedFolder, wasUnified == unified else { return }
        for uid in done {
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
        await move(uids: uids, missing: "Fant ingen mappe for slettede elementer på serveren.") { self.folder(.trash, for: $0) }
    }

    func archive(uids: [UInt32]) async {
        await move(uids: uids, missing: "Fant ingen arkivmappe på serveren.") { self.folder(.archive, for: $0) }
    }

    func moveToJunk(uids: [UInt32]) async {
        await move(uids: uids, missing: "Fant ingen søppelpost-mappe på serveren.") { self.folder(.junk, for: $0) }
    }

    /// Flytter e-poster fra mappen som vises nå til en bestemt mappe (bare én konto, ikke i «Alle innbokser»).
    func move(uids: [UInt32], to target: MailFolder) async {
        guard !unified, target != selectedFolder else { return }
        await move(uids: uids, missing: "Fant ikke mappen.") { _ in target }
    }

    /// Flytter e-poster fra lista. `target` gir mappen i hver konto (viktig i «Alle innbokser»).
    /// Velger neste e-post i lista etterpå. Returnerer true hvis noe ble flyttet.
    @discardableResult
    func move(uids: [UInt32], missing: String, target: (Account) -> MailFolder?) async -> Bool {
        guard !uids.isEmpty else { return false }
        let source = selectedFolder
        let wasUnified = unified
        var removed = Set<UInt32>()
        for g in grouped(uids) {
            guard let t = target(g.account) else {
                errorMessage = missing
                continue
            }
            guard t.path != g.folder else { continue }
            if await withClient(g.account, { try await $0.move(uids: g.serverUIDs, from: g.folder, to: t.path) }) {
                // Spamfilteret lærer av at du flytter til eller fra søppelpost.
                learnFromMove(g.listUIDs, from: wasUnified ? .inbox : source.kind, to: t.kind)
                removed.formUnion(g.listUIDs)
            }
        }
        guard !removed.isEmpty, source == selectedFolder, wasUnified == unified else { return !removed.isEmpty }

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
        return true
    }

    /// E-poster dratt fra lista og sluppet på en mappe.
    func handleDrop(_ payload: String, on target: MailFolder) async {
        guard !unified, let decoded = Self.decodeDrag(payload),
              decoded.0 == selectedFolder.path, target != selectedFolder else { return }
        let uids = decoded.1
        if target.kind == .trash {
            await delete(uids: uids)
        } else {
            await move(uids: uids, to: target)
        }
    }

    static func encodeDrag(folder: MailFolder, uids: [UInt32]) -> String {
        "mailpulse-uids\n\(folder.path)\n" + uids.map(String.init).joined(separator: ",")
    }

    static func decodeDrag(_ s: String) -> (String, [UInt32])? {
        let parts = s.components(separatedBy: "\n")
        guard parts.count == 3, parts[0] == "mailpulse-uids" else { return nil }
        let uids = parts[2].split(separator: ",").compactMap { UInt32($0) }
        return uids.isEmpty ? nil : (parts[1], uids)
    }

    // MARK: - Felles

    /// Kobler til, gjør jobben, oppdaterer antall uleste og kobler fra. Viser feilmelding ved feil.
    @discardableResult
    func withClient(_ work: (IMAPClient) async throws -> Void) async -> Bool {
        guard let account else { return false }
        return await withClient(account, work)
    }

    /// Som over, men for en bestemt konto (brukes i «Alle innbokser»).
    @discardableResult
    func withClient(_ account: Account, _ work: (IMAPClient) async throws -> Void) async -> Bool {
        do {
            let client = try await IMAPClient.connect(account: account, password: try Keychain.password(for: account.email))
            do {
                try await work(client)
            } catch {
                await client.logout()
                throw error
            }
            await client.logout()
            scheduleCountRefresh(for: account)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// Antall uleste oppdateres litt etter handlingen (lest, flytt, slett), ikke før den regnes som ferdig.
    /// Flere handlinger rett etter hverandre gir bare én oppdatering, og forbindelsen er ledig imens.
    func scheduleCountRefresh(for account: Account) {
        let email = account.email
        countRefreshTasks[email]?.cancel()
        countRefreshTasks[email] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.countRefreshTasks[email] = nil
            guard let pw = try? Keychain.password(for: email),
                  let client = try? await IMAPClient.connect(account: account, password: pw) else { return }
            if email == self.account?.email {
                await self.updateUnreadCounts(using: client)
            } else {
                var perFolder = self.otherUnreadCounts[email] ?? [:]
                let paths = MailFolder.countable(self.folderCache[email] ?? [.inbox])
                for (path, n) in (try? await client.unseenCounts(paths)) ?? [:] { perFolder[path] = n }
                self.otherUnreadCounts[email] = perFolder
                let inbox = self.folderCache[email]?.first { $0.kind == .inbox }?.path ?? "INBOX"
                if let n = perFolder[inbox] { self.otherInboxUnread[email] = n }
            }
            await client.logout()
        }
    }

    /// Antall uleste i hver mappe. Feiler én mappe, hoppes den bare over.
    func updateUnreadCounts(using client: IMAPClient) async {
        // Alle mappene spørres på én gang (før: én og én, som tok lang tid med mange mapper).
        guard let counts = try? await client.unseenCounts(MailFolder.countable(folders)) else { return }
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
              window.identifier?.rawValue != "mailpulse.message" else { return false }
        guard let responder = window.firstResponder else { return true }
        if responder is NSText { return false }   // søkefelt og andre tekstfelt
        let name = String(describing: type(of: responder))
        if name.hasPrefix("WK") { return false }   // teksten i en e-post
        return true
    }
}
