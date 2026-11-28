import Foundation
import SwiftUI
import AppKit

/// Appens tilstand. E-post holdes kun i minnet – ingenting lagres på disken.
@MainActor
final class MailStore: ObservableObject {
    @Published var account: Account? = Account.load()
    @Published var folders: [MailFolder] = [.inbox]
    @Published var selectedFolder: MailFolder = .inbox
    /// Antall uleste i innboksen. Vises også som tall på app-ikonet i Docken.
    @Published var inboxUnread = 0 {
        didSet { NSApp.dockTile.badgeLabel = inboxUnread > 0 ? "\(inboxUnread)" : nil }
    }
    /// Antall uleste per mappe (nøkkel: mappens sti på serveren).
    @Published var unreadCounts: [String: Int] = [:]
    @Published var messages: [MessageSummary] = []
    @Published var selectedUID: UInt32?
    @Published var currentMessage: MessageBody?
    @Published var isLoading = false
    @Published var isLoadingMessage = false
    @Published var errorMessage: String?
    @Published var showCompose = false
    @Published var showAssistant = false
    @Published var draft = OutgoingDraft()
    @Published var searchText = ""
    @Published var unreadOnly = false
    /// Adresser du har sendt e-post til. Hentes fra «Sendte elementer» og holdes bare i minnet.
    @Published var knownSenders: Set<String> = []
    /// Adresser du selv har sagt at du stoler på.
    @Published var trustedSenders: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "trustedSenders.v1") ?? [])

    /// Valg for bilder fra internett. Lagres mellom oppstarter.
    @Published var imagesAlwaysAll = UserDefaults.standard.bool(forKey: "images.all.v1")
    @Published var imagesSenders: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "images.senders.v1") ?? [])
    @Published var imagesDomains: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "images.domains.v1") ?? [])
    /// «Last ned bilder» for én e-post gjelder bare til appen lukkes.
    @Published var imagesThisSession: Set<String> = []

    /// Åpne e-post også i eget vindu ved vanlig klikk. Lesefeltet vises alltid; dobbeltklikk åpner alltid eget vindu.
    @Published var openInWindow: Bool = (UserDefaults.standard.object(forKey: "openInWindow.v2") as? Bool) ?? false {
        didSet { UserDefaults.standard.set(openInWindow, forKey: "openInWindow.v2") }
    }

    private var loadedFolders = false
    private var loadedKnownSenders = false
    private let fetchCount = 50

    struct OutgoingDraft {
        var to = ""
        var cc = ""
        var subject = ""
        var body = ""
        var inReplyTo: String?
    }

    // MARK: - Konto

    /// Tester innloggingen før noe lagres.
    func addAccount(_ account: Account, password: String) async throws {
        let client = try await IMAPClient.connect(account: account, password: password)
        await client.logout()
        try Keychain.savePassword(password, for: account.email)
        account.save()
        self.account = account
        await refresh()
    }

    func signOut() {
        if let a = account { Keychain.deletePassword(for: a.email) }
        Account.remove()
        account = nil
        messages = []
        currentMessage = nil
        selectedUID = nil
        folders = [.inbox]
        selectedFolder = .inbox
        inboxUnread = 0
        unreadCounts = [:]
        knownSenders = []
        loadedFolders = false
        loadedKnownSenders = false
    }

    func password() throws -> String {
        guard let a = account else { throw MailError.invalidInput("Ingen konto.") }
        return try Keychain.password(for: a.email)
    }

    func folder(_ kind: MailFolder.Kind) -> MailFolder? {
        folders.first { $0.kind == kind }
    }

    // MARK: - Lese

    func refresh() async {
        guard let account else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let client = try await IMAPClient.connect(account: account, password: try password())
            if !loadedFolders, let list = try? await client.listFolders(), !list.isEmpty {
                folders = list
                loadedFolders = true
            }
            let folderPath = selectedFolder.path
            let list = try await client.fetchRecent(mailbox: folderPath, count: fetchCount)
            if selectedFolder.path == folderPath { messages = list }
            // Antall uleste i hver mappe. Feiler én mappe, hoppes den bare over.
            var counts: [String: Int] = [:]
            for f in folders {
                if let n = try? await client.unseenCount(f.path) { counts[f.path] = n }
            }
            unreadCounts = counts
            if let n = counts["INBOX"] ?? folders.first(where: { $0.kind == .inbox }).flatMap({ counts[$0.path] }) {
                inboxUnread = n
            }
            // Valgfritt: feiler dette, virker appen som før, bare uten «Kjent avsender».
            if !loadedKnownSenders, let sent = folder(.sent),
               let known = try? await client.sentRecipients(sentFolder: sent.path, limit: 300) {
                knownSenders = known
                loadedKnownSenders = true
            }
            await client.logout()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func select(folder: MailFolder) async {
        guard folder != selectedFolder else { return }
        selectedFolder = folder
        messages = []
        selectedUID = nil
        currentMessage = nil
        await refresh()
    }

    func open(uid: UInt32) async {
        guard let account else { return }
        isLoadingMessage = true
        currentMessage = nil
        defer { isLoadingMessage = false }
        do {
            let client = try await IMAPClient.connect(account: account, password: try password())
            let body = try await client.fetchMessage(uid: uid, mailbox: selectedFolder.path)
            await client.logout()
            guard selectedUID == uid else { return }   // brukeren har valgt en annen melding imens
            currentMessage = body
            if let i = messages.firstIndex(where: { $0.uid == uid }), !messages[i].seen {
                messages[i].seen = true
                markedRead(in: selectedFolder)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Trekker én fra telleren for mappen når en ulest e-post åpnes.
    private func markedRead(in folder: MailFolder) {
        if let n = unreadCounts[folder.path] { unreadCounts[folder.path] = max(0, n - 1) }
        if folder.kind == .inbox { inboxUnread = max(0, inboxUnread - 1) }
    }

    /// Henter en hel e-post (til eget vindu). Markeres som lest.
    func fetchBody(uid: UInt32, folder: MailFolder) async throws -> MessageBody {
        guard let account else { throw MailError.invalidInput("Ingen konto.") }
        let client = try await IMAPClient.connect(account: account, password: try password())
        let body = try await client.fetchMessage(uid: uid, mailbox: folder.path)
        await client.logout()
        if folder == selectedFolder, let i = messages.firstIndex(where: { $0.uid == uid }), !messages[i].seen {
            messages[i].seen = true
            markedRead(in: folder)
        }
        return body
    }

    /// Velger neste (+1) eller forrige (-1) e-post i lista.
    func selectAdjacent(_ step: Int) {
        let list = visibleMessages
        guard !list.isEmpty else { return }
        guard let uid = selectedUID, let i = list.firstIndex(where: { $0.uid == uid }) else {
            selectedUID = list.first?.uid
            return
        }
        let j = min(max(i + step, 0), list.count - 1)
        selectedUID = list[j].uid
    }

    var visibleMessages: [MessageSummary] {
        var list = messages
        if unreadOnly { list = list.filter { !$0.seen || $0.uid == selectedUID } }
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            list = list.filter {
                $0.from.lowercased().contains(q) || $0.subject.lowercased().contains(q) || $0.to.lowercased().contains(q)
            }
        }
        return list
    }

    /// I Sendt og Utkast er det mottakeren som er interessant, ikke deg selv.
    var showsRecipients: Bool {
        selectedFolder.kind == .sent || selectedFolder.kind == .drafts
    }

    // MARK: - Flytte

    var canArchive: Bool { folder(.archive) != nil && selectedFolder.kind == .inbox }
    var canMoveToJunk: Bool { folder(.junk) != nil && selectedFolder.kind != .junk }

    func deleteCurrent() async {
        guard selectedFolder.kind != .trash else {
            errorMessage = "E-posten ligger allerede i «Slettede elementer». Den slettes for godt av Gmail etter 30 dager."
            return
        }
        await moveCurrent(to: .trash, missing: "Fant ingen mappe for slettede elementer på serveren.")
    }

    func archiveCurrent() async {
        await moveCurrent(to: .archive, missing: "Fant ingen arkivmappe på serveren.")
    }

    func moveCurrentToJunk() async {
        await moveCurrent(to: .junk, missing: "Fant ingen søppelpost-mappe på serveren.")
    }

    private func moveCurrent(to kind: MailFolder.Kind, missing: String) async {
        guard let uid = selectedUID else { return }
        _ = await move(uid: uid, from: selectedFolder, to: kind, missing: missing)
    }

    /// Flytter en e-post (f.eks. fra et eget vindu). Returnerer true hvis det gikk.
    @discardableResult
    func move(uid: UInt32, from source: MailFolder, to kind: MailFolder.Kind, missing: String? = nil) async -> Bool {
        guard let account else { return false }
        guard let target = folder(kind) else {
            errorMessage = missing ?? "Fant ikke mappen på serveren."
            return false
        }
        if source.kind == .trash && kind == .trash {
            errorMessage = "E-posten ligger allerede i «Slettede elementer». Den slettes for godt av Gmail etter 30 dager."
            return false
        }
        do {
            let client = try await IMAPClient.connect(account: account, password: try password())
            try await client.move(uid: uid, from: source.path, to: target.path)
            await client.logout()
            guard source == selectedFolder else { return true }
            let list = visibleMessages
            var nextUID: UInt32? = nil
            if let i = list.firstIndex(where: { $0.uid == uid }) {
                if i + 1 < list.count {
                    nextUID = list[i + 1].uid
                } else if i > 0 {
                    nextUID = list[i - 1].uid
                }
            }
            messages.removeAll { $0.uid == uid }
            currentMessage = nil
            selectedUID = nextUID
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Sikkerhet

    func assessment(for m: MessageSummary) -> SafetyAssessment {
        Safety.assess(from: m.from, replyTo: m.replyTo, subject: m.subject, authResults: m.authResults,
                      known: knownSenders, trusted: trustedSenders)
    }

    func assessment(for m: MessageBody) -> SafetyAssessment {
        Safety.assess(from: m.from, replyTo: m.replyTo, subject: m.subject, authResults: m.authResults,
                      known: knownSenders, trusted: trustedSenders)
    }

    func trustSender(of m: MessageBody) {
        let address = MIME.address(from: m.from).lowercased()
        guard !address.isEmpty else { return }
        trustedSenders.insert(address)
        UserDefaults.standard.set(Array(trustedSenders).sorted(), forKey: "trustedSenders.v1")
    }

    // MARK: - Bilder fra internett

    func imagesAllowed(for m: MessageBody) -> Bool {
        let address = MIME.address(from: m.from).lowercased()
        return imagesAlwaysAll
            || imagesSenders.contains(address)
            || imagesDomains.contains(Safety.domain(of: address))
            || imagesThisSession.contains(imageKey(m))
    }

    private func imageKey(_ m: MessageBody) -> String {
        m.messageID.isEmpty ? "\(selectedFolder.path)#\(selectedUID ?? 0)" : m.messageID
    }

    func allowImagesOnce(_ m: MessageBody) {
        imagesThisSession.insert(imageKey(m))
    }

    func allowImagesEverywhere() {
        imagesAlwaysAll = true
        UserDefaults.standard.set(true, forKey: "images.all.v1")
    }

    func allowImages(fromSenderOf m: MessageBody) {
        imagesSenders.insert(MIME.address(from: m.from).lowercased())
        UserDefaults.standard.set(Array(imagesSenders).sorted(), forKey: "images.senders.v1")
    }

    func allowImages(fromDomainOf m: MessageBody) {
        let domain = Safety.domain(of: MIME.address(from: m.from).lowercased())
        guard !domain.isEmpty else { return }
        imagesDomains.insert(domain)
        UserDefaults.standard.set(Array(imagesDomains).sorted(), forKey: "images.domains.v1")
    }

    /// Tilbake til standard: ingen bilder lastes ned automatisk.
    func resetImageChoices() {
        imagesAlwaysAll = false
        imagesSenders = []
        imagesDomains = []
        imagesThisSession = []
        for key in ["images.all.v1", "images.senders.v1", "images.domains.v1"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    // MARK: - Skrive

    func compose() {
        draft = OutgoingDraft()
        showCompose = true
    }

    func reply(to message: MessageBody? = nil) { startReply(message ?? currentMessage, all: false) }
    func replyAll(to message: MessageBody? = nil) { startReply(message ?? currentMessage, all: true) }

    private func startReply(_ message: MessageBody?, all: Bool) {
        guard let m = message else { return }
        var d = OutgoingDraft()
        let replyAddress = MIME.address(from: m.replyTo.isEmpty ? m.from : m.replyTo)
        d.to = replyAddress
        if all {
            let me = account?.email.lowercased() ?? ""
            let others = Safety.emailAddresses(in: m.to + "," + m.cc)
                .filter { $0 != me && $0 != replyAddress.lowercased() }
                .sorted()
            d.cc = others.joined(separator: ", ")
        }
        d.subject = Self.prefixed(m.subject, with: "Re:", alternatives: ["re:", "sv:"])
        d.body = "\n\n\(MIME.displayName(from: m.from)) skrev:\n\(Self.quote(m))"
        d.inReplyTo = m.messageID
        draft = d
        showCompose = true
    }

    func forward(_ message: MessageBody? = nil) {
        guard let m = message ?? currentMessage else { return }
        var d = OutgoingDraft()
        d.subject = Self.prefixed(m.subject, with: "VS:", alternatives: ["vs:", "fw:", "fwd:"])
        var header = "\n\n---------- Videresendt e-post ----------\nFra: \(m.from)\n"
        if let date = m.date { header += "Dato: \(date.formatted(date: .long, time: .shortened))\n" }
        header += "Emne: \(m.subject)\nTil: \(m.to)\n"
        if !m.cc.isEmpty { header += "Kopi: \(m.cc)\n" }
        d.body = header + "\n" + (m.plainText ?? HTMLText.strip(m.html ?? ""))
        draft = d
        showCompose = true
    }

    private static func prefixed(_ subject: String, with prefix: String, alternatives: [String]) -> String {
        let lower = subject.lowercased()
        return alternatives.contains(where: { lower.hasPrefix($0) }) ? subject : "\(prefix) \(subject)"
    }

    private static func quote(_ m: MessageBody) -> String {
        (m.plainText ?? HTMLText.strip(m.html ?? ""))
            .components(separatedBy: .newlines).map { "> " + $0 }.joined(separator: "\n")
    }

    func send() async throws {
        guard let account else { return }
        func list(_ s: String) -> [String] {
            s.split(whereSeparator: { $0 == "," || $0 == ";" })
             .map { MIME.address(from: String($0)) }
             .filter { !$0.isEmpty }
        }
        let msg = OutgoingMessage(to: list(draft.to), cc: list(draft.cc),
                                  subject: draft.subject, body: draft.body, inReplyTo: draft.inReplyTo)
        try await SMTPClient.send(msg, account: account, password: try password())
        showCompose = false
        draft = OutgoingDraft()
    }
}
