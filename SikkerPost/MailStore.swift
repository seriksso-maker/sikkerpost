import Foundation
import SwiftUI
import AppKit

/// Appens tilstand. E-post holdes kun i minnet – ingenting lagres på disken.
@MainActor
final class MailStore: ObservableObject {
    /// Alle kontoene som er lagt inn.
    @Published var accounts: [Account]
    /// Kontoen som vises nå.
    @Published var account: Account?
    /// Uleste i innboksen til de andre kontoene (nøkkel: e-postadresse).
    @Published var otherInboxUnread: [String: Int] = [:] {
        didSet { updateDockBadge() }
    }
    @Published var showAddAccount = false
    /// Mappene til hver konto (nøkkel: e-postadresse), så alle kan vises i sidepanelet samtidig.
    @Published var folderCache: [String: [MailFolder]] = [:]
    /// Uleste per mappe for kontoene som ikke vises nå.
    @Published var otherUnreadCounts: [String: [String: Int]] = [:]
    @Published var folders: [MailFolder] = [.inbox]
    @Published var selectedFolder: MailFolder = .inbox
    /// Antall uleste i innboksen. Vises også som tall på app-ikonet i Docken.
    @Published var inboxUnread = 0 {
        didSet { updateDockBadge() }
    }
    /// Antall uleste per mappe (nøkkel: mappens sti på serveren).
    @Published var unreadCounts: [String: Int] = [:]
    @Published var messages: [MessageSummary] = []
    /// E-posten som vises i lesefeltet. Når den endres, blir den også den eneste valgte.
    @Published var selectedUID: UInt32? {
        didSet {
            if let u = selectedUID {
                if !selection.contains(u) { selection = [u] }
            } else {
                selection = []
            }
        }
    }
    /// Alle valgte e-poster (⌘-klikk, ⇧-klikk, ⌘A).
    @Published var selection: Set<UInt32> = []
    /// Treff fra AI-assistentens søk. Lista viser bare disse til filteret fjernes.
    @Published var aiFilter: AIFilter?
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

    var loadedFolders = false
    private var loadedKnownSenders = false
    private let fetchCount = 50

    struct OutgoingDraft {
        var to = ""
        var cc = ""
        var subject = ""
        var body = ""
        var inReplyTo: String?
        var attachments: [OutgoingAttachment] = []
    }

    init() {
        let list = Account.loadAll()
        accounts = list
        account = Account.initialActive(in: list)
    }

    /// Tallet på app-ikonet: uleste i innboksen til alle kontoene.
    private func updateDockBadge() {
        let total = inboxUnread + otherInboxUnread.values.reduce(0, +)
        NSApp.dockTile.badgeLabel = total > 0 ? "\(total)" : nil
    }

    // MARK: - Konto

    /// Tester innloggingen før noe lagres. Kontoen blir den som vises.
    func addAccount(_ account: Account, password: String) async throws {
        let client = try await IMAPClient.connect(account: account, password: password)
        await client.logout()
        try Keychain.savePassword(password, for: account.email)
        if let i = accounts.firstIndex(where: { $0.email.lowercased() == account.email.lowercased() }) {
            accounts[i] = account
        } else {
            accounts.append(account)
        }
        Account.saveAll(accounts)
        showAddAccount = false
        if self.account == account {
            await refresh()
        } else {
            await switchAccount(to: account)
        }
    }

    /// Bytter til en annen konto (og eventuelt rett til en av mappene der).
    /// E-posten til den forrige holdes ikke i minnet.
    func switchAccount(to a: Account, folder: MailFolder? = nil) async {
        guard a != account else {
            if let folder { await select(folder: folder) }
            return
        }
        if let old = account {
            otherUnreadCounts[old.email] = unreadCounts
            otherInboxUnread[old.email] = inboxUnread
        }
        resetMailboxState()
        MessageWindows.closeAll()
        if let cached = folderCache[a.email], !cached.isEmpty { folders = cached }
        if let folder { selectedFolder = folder }
        account = a
        UserDefaults.standard.set(a.email, forKey: Account.activeKey)
        otherInboxUnread[a.email] = nil
        await refresh()
    }

    /// Fjerner kontoen som vises nå, og sletter passordet. Andre kontoer berøres ikke.
    func signOut() {
        if let a = account {
            Keychain.deletePassword(for: a.email)
            accounts.removeAll { $0.email == a.email }
            Account.saveAll(accounts)
        }
        resetMailboxState()
        MessageWindows.closeAll()
        if let next = accounts.first {
            account = next
            UserDefaults.standard.set(next.email, forKey: Account.activeKey)
            otherInboxUnread[next.email] = nil
            Task { await refresh() }
        } else {
            account = nil
            UserDefaults.standard.removeObject(forKey: Account.activeKey)
            otherInboxUnread = [:]
        }
    }

    private func resetMailboxState() {
        messages = []
        currentMessage = nil
        selectedUID = nil
        selection = []
        aiFilter = nil
        folders = [.inbox]
        selectedFolder = .inbox
        inboxUnread = 0
        unreadCounts = [:]
        knownSenders = []
        searchText = ""
        loadedFolders = false
        loadedKnownSenders = false
    }

    /// Antall uleste i innboksen til de andre kontoene, til kontovelgeren og app-ikonet.
    /// Feiler en konto, hoppes den bare over.
    func refreshOtherAccounts() async {
        let others = accounts.filter { $0.email != account?.email }
        var counts: [String: Int] = [:]
        for a in others {
            guard let pw = try? Keychain.password(for: a.email),
                  let client = try? await IMAPClient.connect(account: a, password: pw) else { continue }
            if let list = try? await client.listFolders(), !list.isEmpty { folderCache[a.email] = list }
            var perFolder: [String: Int] = [:]
            for f in folderCache[a.email] ?? [.inbox] {
                if let n = try? await client.unseenCount(f.path) { perFolder[f.path] = n }
            }
            otherUnreadCounts[a.email] = perFolder
            if let n = perFolder["INBOX"] ?? perFolder.first(where: { $0.key.uppercased() == "INBOX" })?.value {
                counts[a.email] = n
            }
            await client.logout()
        }
        otherInboxUnread = counts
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
            // Byttet brukeren konto mens vi koblet til, gjelder ikke svaret lenger.
            guard self.account == account else { await client.logout(); return }
            if !loadedFolders, let list = try? await client.listFolders(), !list.isEmpty {
                folders = list
                loadedFolders = true
                folderCache[account.email] = list
                // Mappen som ble valgt i sidepanelet før kontoen var lastet: bruk serverens utgave.
                if let same = list.first(where: { $0.path == selectedFolder.path }) { selectedFolder = same }
            }
            let folderPath = selectedFolder.path
            let list: [MessageSummary]
            if let filter = aiFilter, filter.folder == folderPath {
                list = try await client.fetchSummaries(mailbox: folderPath, uids: Array(filter.uids.sorted().suffix(500)))
            } else {
                list = try await client.fetchRecent(mailbox: folderPath, count: fetchCount)
            }
            guard self.account == account else { await client.logout(); return }
            if selectedFolder.path == folderPath { messages = list }
            await updateUnreadCounts(using: client)
            // Fjern valg av e-poster som ikke lenger finnes.
            let present = Set(messages.map(\.uid))
            if !selection.isSubset(of: present) { selection = selection.intersection(present) }
            // Valgfritt: feiler dette, virker appen som før, bare uten «Kjent avsender».
            if !loadedKnownSenders, let sent = folder(.sent),
               let known = try? await client.sentRecipients(sentFolder: sent.path, limit: 300) {
                knownSenders = known
                loadedKnownSenders = true
            }
            await client.logout()
        } catch {
            if self.account == account { errorMessage = error.localizedDescription }
        }
        if accounts.count > 1 { await refreshOtherAccounts() }
    }

    func select(folder: MailFolder) async {
        guard folder != selectedFolder else { return }
        selectedFolder = folder
        aiFilter = nil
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

    func deleteCurrent() async { await delete(uids: actionUIDs) }
    func archiveCurrent() async { await archive(uids: actionUIDs) }
    func moveCurrentToJunk() async { await moveToJunk(uids: actionUIDs) }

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

    /// Slår av «last ned bilder i all e-post» (valg for enkeltavsendere beholdes).
    func setImagesAlways(_ on: Bool) {
        if on { allowImagesEverywhere(); return }
        imagesAlwaysAll = false
        UserDefaults.standard.set(false, forKey: "images.all.v1")
    }

    /// Fjerner «Last ned» for denne ene e-posten, og eventuelle «alltid»-valg for avsenderen.
    func blockImages(for m: MessageBody) {
        let address = MIME.address(from: m.from).lowercased()
        imagesThisSession.remove(m.messageID.isEmpty ? "\(selectedFolder.path)#\(selectedUID ?? 0)" : m.messageID)
        imagesSenders.remove(address)
        imagesDomains.remove(Safety.domain(of: address))
        UserDefaults.standard.set(Array(imagesSenders).sorted(), forKey: "images.senders.v1")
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
        draft = makeReply(to: m, all: all)
        showCompose = true
    }

    /// Fyller ut mottaker, emne og sitat for et svar.
    func makeReply(to m: MessageBody, all: Bool) -> OutgoingDraft {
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
        return d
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
        d.attachments = m.attachments.map {
            OutgoingAttachment(filename: $0.filename, mimeType: $0.mimeType, data: $0.data)
        }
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
        let total = draft.attachments.reduce(0) { $0 + $1.data.count }
        guard total <= OutgoingAttachment.maxTotalBytes else {
            throw MailError.invalidInput("Vedleggene er for store (\(OutgoingAttachment.sizeText(total))). Til sammen kan de være opptil \(OutgoingAttachment.sizeText(OutgoingAttachment.maxTotalBytes)).")
        }
        let msg = OutgoingMessage(to: list(draft.to), cc: list(draft.cc),
                                  subject: draft.subject, body: draft.body, inReplyTo: draft.inReplyTo,
                                  attachments: draft.attachments)
        try await SMTPClient.send(msg, account: account, password: try password())
        showCompose = false
        draft = OutgoingDraft()
    }
}
