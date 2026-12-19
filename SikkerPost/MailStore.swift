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
    @Published var messages: [MessageSummary] = [] {
        didSet {
            // Bare flagg endret (lest, stjerne, besvart)? Da er samtalene, oppslaget og
            // sikkerhetsvurderingene de samme, og trenger ikke regnes ut på nytt.
            let sameMessages = oldValue.count == messages.count
                && zip(oldValue, messages).allSatisfy { $0.uid == $1.uid && $0.messageID == $1.messageID && $0.from == $1.from }
            if !sameMessages {
                threads = MessageThreads.build(messages)
                messageIndex = Dictionary(messages.enumerated().map { ($1.uid, $0) }, uniquingKeysWith: { a, _ in a })
            }
            let keptAssessments = assessmentCache
            invalidateListCaches()
            if sameMessages { assessmentCache = keptAssessments }
            rememberFolderList()
        }
    }
    /// Hvor i `messages` hver e-post ligger (nøkkel: uid), så oppslag går fort.
    var messageIndex: [UInt32: Int] = [:]
    /// Økes hver gang lista eller noe den avhenger av endres.
    var listVersion = 0
    /// Ferdig utregnet: synlige rader, kategori og sikkerhetsvurdering per e-post (se Performance.swift).
    var visibleCache: (key: VisibleKey, list: [MessageSummary])?
    var categoryCache: [UInt32: MailCategory] = [:]
    var assessmentCache: [UInt32: SafetyAssessment] = [:]
    var priorityCache: [UInt32: Priority] = [:]
    /// Tall til oversikten og kategorilinja, regnet ut én gang per endring (se Performance.swift).
    var derivedCache: [String: (key: DerivedKey, value: Any)] = [:]
    /// Siste liste i hver mappe (nøkkel: «e-post|mappe»), så mappen vises med en gang du går tilbake til den.
    /// Bare i minnet.
    var folderMessages: [String: [MessageSummary]] = [:]
    /// Henting på forhånd av e-postene rundt den som er åpen.
    var prefetchTask: Task<Void, Never>?
    /// Utsatt oppdatering av antall uleste per konto (se scheduleCountRefresh).
    var countRefreshTasks: [String: Task<Void, Never>] = [:]
    /// Ekstra e-post i samtaler (egne svar fra Sendt/«Alle e-poster»), så de ikke hentes ved hvert klikk.
    var conversationExtras: [String: (date: Date, folder: String, list: [MessageSummary])] = [:]
    /// Oppdatering av de andre kontoene som kjører i bakgrunnen.
    var otherAccountsTask: Task<Void, Never>?
    /// Samtalene i lista (bygges på nytt når lista endres).
    private(set) var threads = MessageThreads.Result()
    /// Vis e-post samlet i samtaler.
    @Published var threadsEnabled: Bool = (UserDefaults.standard.object(forKey: "threads.v1") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(threadsEnabled, forKey: "threads.v1") }
    }
    /// «Alle innbokser»: innboksene til alle kontoene i én liste.
    @Published var unified = false
    /// Samtalen som vises i lesefeltet (eldste først), og hvilken av e-postene som er åpen.
    @Published var conversation: [ConversationItem] = []
    @Published var conversationFocus: String?
    /// Løpenumre for e-post i «Alle innbokser» (nøkkel: «e-post|uid»). Holdes like mellom oppdateringer.
    var unifiedKeys: [String: UInt32] = [:]
    var nextUnifiedKey: UInt32 = 1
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
    /// Kategorien som vises i innboksen (nil = alle).
    @Published var categoryFilter: MailCategory?
    /// Smart visning i sidepanelet (Viktig, Venter på meg, Oppfølging). nil = vanlig mappe.
    @Published var smartView: SmartView?
    /// Rekkefølgen i lista: nyeste først eller høyest prioritet først.
    @Published var listSort: ListSort = ListSort(rawValue: UserDefaults.standard.string(forKey: ListSort.key) ?? "") ?? .newest {
        didSet { UserDefaults.standard.set(listSort.rawValue, forKey: ListSort.key) }
    }
    /// Regel som lages fra høyreklikkmenyen («Lag regel …»).
    @Published var ruleDraft: MailRule?
    /// Det siste søket med filtre (fylles inn igjen neste gang filtervinduet åpnes).
    @Published var lastSearch: SearchCriteria?
    @Published var currentMessage: MessageBody?
    @Published var isLoading = false
    @Published var isLoadingMessage = false
    @Published var errorMessage: String?
    @Published var showCompose = false
    @Published var showAssistant = false
    /// Utkastet i skrivevinduet. Lagres i DraftModel, så bare skrivevinduet tegnes på nytt mens du skriver.
    var draft: OutgoingDraft {
        get { DraftModel.shared.draft }
        set { DraftModel.shared.draft = newValue }
    }
    @Published var searchText = ""
    @Published var unreadOnly = false
    /// Adresser du har sendt e-post til. Hentes fra «Sendte elementer» og holdes bare i minnet.
    @Published var knownSenders: Set<String> = [] {
        didSet { invalidateListCaches() }
    }
    /// Adresser du selv har sagt at du stoler på.
    @Published var trustedSenders: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "trustedSenders.v1") ?? []) {
        didSet { invalidateListCaches() }
    }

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

    struct OutgoingDraft: Equatable {
        /// Følger utkastet fra det åpnes til det sendes eller forkastes (også gjennom automatisk lagring).
        var id = UUID()
        var to = ""
        var cc = ""
        var subject = ""
        /// Teksten du skriver, med formatering (fet, kursiv, lister, lenker …).
        var rich = NSAttributedString()
        /// Sitat eller videresendt e-post som legges under teksten din (HTML og ren tekst).
        var quoteHTML: String?
        var quoteText: String?
        var inReplyTo: String?
        var attachments: [OutgoingAttachment] = []
        /// Kontoen det sendes fra. nil = kontoen som vises.
        var fromEmail: String?
        /// S/MIME: signer og/eller krypter.
        var sign = false
        var encrypt = false

        /// Teksten uten formatering. Settes den, blir teksten vanlig (uformatert).
        var body: String {
            get { rich.string }
            set { rich = RichText.plain(newValue) }
        }

        /// Ren tekst-utgaven av hele e-posten (tekst + sitat).
        var fullText: String {
            let main = RichText.plainText(of: rich)
            guard let q = quoteText, !q.isEmpty else { return main }
            return main + "\n\n" + q
        }

        /// HTML-utgaven av hele e-posten.
        var fullHTML: String { RichText.document(body: rich, quoteHTML: quoteHTML) }
    }

    /// Den ene utgaven av appens tilstand (brukes av varsler og når appen avsluttes).
    static weak var shared: MailStore?

    /// Utkast som er lagret på serveren (nøkkel: utkastets id).
    var draftRefs: [UUID: DraftRef] = [:]
    /// Lagring/sletting av utkast i kø, så de skjer i riktig rekkefølge.
    var draftJobs: [UUID: Task<Void, Never>] = [:]
    /// Utkast som er sendt eller forkastet og ikke skal lagres igjen.
    var closedDrafts: Set<UUID> = []
    /// «Utkast lagret kl. …» i skrivevinduet.
    @Published var draftStatus: String?
    /// E-post som venter i noen sekunder før den sendes (kan angres).
    @Published var pendingSends: [PendingSend] = []
    /// Kort beskjed nederst i vinduet («Sendt», «Utsatt til …»).
    @Published var toast: String?
    /// Knapp i beskjeden, f.eks. «Angre» når spamfilteret har flyttet noe.
    @Published var toastActionLabel: String?
    var toastAction: (() -> Void)?
    var toastTask: Task<Void, Never>?
    /// Planlagte e-poster og utsatte e-poster (lagres mellom oppstarter, uten innholdet).
    @Published var scheduled: [ScheduledSend] = ScheduledSend.load()
    @Published var snoozes: [Snooze] = Snooze.load()
    @Published var showScheduledList = false
    @Published var snoozeRequest: SnoozeRequest?
    let watcher = NewMailWatcher()
    var backgroundStarted = false

    init() {
        let list = Account.loadAll()
        accounts = list
        account = Account.initialActive(in: list)
        Self.shared = self
        Task { @MainActor in self.startBackground() }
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
        // Sjekk også utgående server, så du ikke oppdager feil først når du sender.
        do {
            try await SMTPClient.testLogin(account: account, password: password)
        } catch {
            throw MailError.server("Innkommende e-post virker, men utgående server (SMTP) svarte ikke riktig: \(error.localizedDescription). Sjekk SMTP-server og port.")
        }
        try Keychain.savePassword(password, for: account.email)
        if let i = accounts.firstIndex(where: { $0.email.lowercased() == account.email.lowercased() }) {
            accounts[i] = account
        } else {
            accounts.append(account)
        }
        Account.saveAll(accounts)
        watcher.sync(accounts: accounts)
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
        messages = folderMessages[folderKey(a.email, selectedFolder.path)] ?? []
        await refresh()
    }

    /// Fjerner kontoen som vises nå, og sletter passordet. Andre kontoer berøres ikke.
    func signOut() {
        if let a = account {
            forgetConnections(email: a.email)
            Keychain.deletePassword(for: a.email)
            accounts.removeAll { $0.email == a.email }
            Account.saveAll(accounts)
            watcher.sync(accounts: accounts)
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
        unified = false
        conversation = []
        conversationFocus = nil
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
    /// Alle kontoene spørres samtidig. Feiler en konto, hoppes den bare over.
    func refreshOtherAccounts() async {
        let others: [(Account, String)] = accounts.filter { $0.email != account?.email }.compactMap { a in
            (try? Keychain.password(for: a.email)).map { (a, $0) }
        }
        let results = await withTaskGroup(of: (String, [MailFolder]?, [String: Int])?.self) { group in
            for (a, pw) in others {
                let known = folderCache[a.email] ?? []
                group.addTask { await Self.folderStatus(account: a, password: pw, known: known) }
            }
            var out: [(String, [MailFolder]?, [String: Int])] = []
            for await r in group { if let r { out.append(r) } }
            return out
        }
        var counts: [String: Int] = [:]
        for (email, list, perFolder) in results {
            guard accounts.contains(where: { $0.email == email }), email != account?.email else { continue }
            if let list, !list.isEmpty { folderCache[email] = list }
            otherUnreadCounts[email] = perFolder
            if let n = perFolder["INBOX"] ?? perFolder.first(where: { $0.key.uppercased() == "INBOX" })?.value {
                counts[email] = n
            }
        }
        otherInboxUnread = counts
    }

    /// Mappene og antall uleste i hver mappe for én konto (kjøres utenfor hovedtråden).
    /// Mappelista hentes bare når vi ikke har den fra før (den endres sjelden).
    nonisolated static func folderStatus(account a: Account, password: String, known: [MailFolder] = []) async -> (String, [MailFolder]?, [String: Int])? {
        guard let client = try? await IMAPClient.connect(account: a, password: password) else { return nil }
        var list: [MailFolder]? = known
        if known.isEmpty { list = try? await client.listFolders() }
        let paths = MailFolder.countable(list?.isEmpty == false ? list! : [.inbox])
        let perFolder = (try? await client.unseenCounts(paths)) ?? [:]
        await client.logout()
        return (a.email, list, perFolder)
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
        if unified {
            // Et AI-søk gjelder én konto, så da forlates «Alle innbokser».
            if aiFilter == nil {
                await refreshUnified()
                return
            }
            unified = false
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let client = try await IMAPClient.connect(account: account, password: try password(), mailbox: selectedFolder.path)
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
            var list: [MessageSummary]
            if let filter = aiFilter, filter.folder == folderPath {
                list = try await client.fetchSummaries(mailbox: folderPath, uids: Array(filter.uids.sorted().suffix(500)))
            } else {
                // Har vi lista fra før, hentes bare flagg og det som er nytt.
                let known = folderMessages[folderKey(account.email, folderPath)] ?? []
                list = try await client.fetchRecent(mailbox: folderPath, count: fetchCount, known: known)
            }
            guard self.account == account else { await client.logout(); return }
            for i in list.indices {
                list[i].accountEmail = account.email
                list[i].folderPath = folderPath
            }
            // Uendret liste (vanlig ved «Hent ny post») skal ikke tegne alt på nytt.
            if selectedFolder.path == folderPath && !unified && messages != list {
                messages = list
            }
            await updateUnreadCounts(using: client)
            // Fjern valg av e-poster som ikke lenger finnes.
            let present = Set(messages.map(\.uid))
            if !selection.isSubset(of: present) { selection = selection.intersection(present) }
            // Valgfritt: feiler dette, virker appen som før, bare uten «Kjent avsender».
            if !loadedKnownSenders, let sent = folder(.sent),
               let blocks = try? await client.sentHeaders(sentFolder: sent.path, limit: 500) {
                knownSenders = Set(blocks.flatMap { Safety.emailAddresses(in: $0.header) })
                AddressBook.shared.importSentFolder(blocks)
                loadedKnownSenders = true
            }
            if folder(.inbox)?.path == folderPath || folderPath.uppercased() == "INBOX" {
                for m in list where !m.isBulk && !m.serverSaysSpam { AddressBook.shared.learnReceived(from: m.from, date: m.date, id: m.messageID) }
            }
            await client.logout()
        } catch {
            if self.account == account { errorMessage = error.localizedDescription }
        }
        // De andre kontoene oppdateres i bakgrunnen, så lista er klar uten å vente på dem.
        if accounts.count > 1 && otherAccountsTask == nil {
            otherAccountsTask = Task { [weak self] in
                await self?.refreshOtherAccounts()
                self?.otherAccountsTask = nil
            }
        }
    }

    func select(folder: MailFolder) async {
        guard folder != selectedFolder || unified else { return }
        if unified {
            unified = false
            MessageWindows.closeAll()
        }
        selectedFolder = folder
        aiFilter = nil
        categoryFilter = nil
        smartView = nil
        // Vis det vi hadde fra sist med en gang; lista oppdateres når serveren har svart.
        messages = account.flatMap { folderMessages[folderKey($0.email, folder.path)] } ?? []
        selectedUID = nil
        currentMessage = nil
        await refresh()
    }

    func open(uid: UInt32) async {
        guard let loc = location(of: uid) else { return }
        let (acc, path, serverUID) = loc
        isLoadingMessage = true
        currentMessage = nil
        conversation = localConversation(for: uid)
        conversationFocus = conversation.first { $0.listUID == uid }?.id
        defer { isLoadingMessage = false }
        do {
            var body = try await loadBody(account: acc, path: path, serverUID: serverUID, unread: message(uid)?.seen == false)
            guard selectedUID == uid else { return }   // brukeren har valgt en annen melding imens
            body.accountEmail = acc.email
            currentMessage = body
            prefetchAround(uid)
            if let i = messages.firstIndex(where: { $0.uid == uid }), !messages[i].seen {
                messages[i].seen = true
                markedRead(email: acc.email, path: path)
            }
            if let i = conversation.firstIndex(where: { $0.listUID == uid }) { conversation[i].summary.seen = true }
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        guard threadsEnabled else { return }
        // Hele samtalen regnes som lest når den åpnes, som i Gmail.
        let unreadInThread = threadMembers(of: uid).filter { $0 != uid && message($0)?.seen == false }
        if !unreadInThread.isEmpty { await setSeen(true, uids: unreadInThread) }
        await extendConversation(for: uid)
    }

    /// Trekker én fra telleren for mappen når en ulest e-post åpnes.
    func markedRead(email: String, path: String) {
        if email == account?.email {
            if let n = unreadCounts[path] { unreadCounts[path] = max(0, n - 1) }
            if folders.first(where: { $0.path == path })?.kind == .inbox || path.uppercased() == "INBOX" {
                inboxUnread = max(0, inboxUnread - 1)
            }
        } else {
            if let n = otherUnreadCounts[email]?[path] { otherUnreadCounts[email]?[path] = max(0, n - 1) }
            if path.uppercased() == "INBOX" || folderCache[email]?.first(where: { $0.path == path })?.kind == .inbox,
               let n = otherInboxUnread[email] {
                otherInboxUnread[email] = max(0, n - 1)
            }
        }
    }

    /// Kontoen, mappen og UID-en på serveren for en e-post i lista.
    func location(of uid: UInt32) -> (Account, String, UInt32)? {
        if let m = message(uid) {
            let email = m.accountEmail.isEmpty ? account?.email : m.accountEmail
            guard let a = accounts.first(where: { $0.email == email }) ?? account else { return nil }
            return (a, m.folderPath.isEmpty ? selectedFolder.path : m.folderPath, m.realUID)
        }
        guard !unified, let account else { return nil }
        return (account, selectedFolder.path, uid)
    }

    func account(email: String) -> Account? {
        accounts.first { $0.email == email }
    }

    /// Henter en hel e-post (til eget vindu). Markeres som lest.
    func fetchBody(uid: UInt32, folder: MailFolder) async throws -> MessageBody {
        guard let current = account else { throw MailError.invalidInput("Ingen konto.") }
        var (acc, path, serverUID) = (current, folder.path, uid)
        if folder == selectedFolder, let loc = location(of: uid) { (acc, path, serverUID) = loc }
        let unread = folder == selectedFolder && message(uid)?.seen == false
        var body = try await loadBody(account: acc, path: path, serverUID: serverUID, unread: unread)
        body.accountEmail = acc.email
        if folder == selectedFolder, let i = messages.firstIndex(where: { $0.uid == uid }), !messages[i].seen {
            messages[i].seen = true
            markedRead(email: acc.email, path: path)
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

    /// Radene i lista. Med samtalevisning er det én rad per samtale (den nyeste e-posten).
    /// Regnes bare ut på nytt når noe som påvirker lista er endret (lista tegnes ofte).
    var visibleMessages: [MessageSummary] {
        let key = VisibleKey(version: listVersion, query: searchText, unreadOnly: unreadOnly,
                             category: categoriesActive ? categoryFilter : nil,
                             selected: selectedUID, threads: threadsEnabled,
                             smart: smartViewActive ? smartView : nil, sort: listSort,
                             followUps: FollowUpStore.shared.version)
        if let cached = visibleCache, cached.key == key { return cached.list }
        let list = sortedForList(computeVisibleMessages())
        visibleCache = (key, list)
        return list
    }

    private func computeVisibleMessages() -> [MessageSummary] {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        func matches(_ m: MessageSummary) -> Bool {
            q.isEmpty || m.from.lowercased().contains(q) || m.subject.lowercased().contains(q) || m.to.lowercased().contains(q)
        }
        guard threadsEnabled else {
            var list = messages
            if categoriesActive, let cat = categoryFilter {
                list = list.filter { category(of: $0) == cat || $0.uid == selectedUID }
            }
            if unreadOnly { list = list.filter { !$0.seen || $0.uid == selectedUID } }
            if smartViewActive, let sv = smartView {
                list = list.filter { matchesSmartView(sv, $0, members: [$0]) || $0.uid == selectedUID }
            }
            return list.filter(matches)
        }
        var out: [MessageSummary] = []
        let cat = categoriesActive ? categoryFilter : nil
        for m in messages where (threads.rep[m.uid] ?? m.uid) == m.uid {
            if let cat, category(of: m) != cat, m.uid != selectedUID { continue }
            let members = (threads.members[m.uid] ?? [m.uid]).compactMap { message($0) }
            if unreadOnly && !members.contains(where: { !$0.seen || $0.uid == selectedUID }) { continue }
            if smartViewActive, let sv = smartView, m.uid != selectedUID, !matchesSmartView(sv, m, members: members) { continue }
            if !q.isEmpty && !members.contains(where: matches) { continue }
            out.append(m)
        }
        return out
    }

    /// Alle e-postene i samme samtale som denne (i lista), nyeste først.
    func threadMembers(of uid: UInt32) -> [UInt32] {
        guard threadsEnabled else { return [uid] }
        return threads.members[threads.rep[uid] ?? uid] ?? [uid]
    }

    /// Raden i lista som viser denne e-posten.
    func rowUID(for uid: UInt32) -> UInt32 {
        threadsEnabled ? (threads.rep[uid] ?? uid) : uid
    }

    /// Bytter ut hver e-post med hele samtalen den hører til (når samtalevisning er på).
    func expandThreads(_ uids: [UInt32]) -> [UInt32] {
        guard threadsEnabled else { return uids }
        var seen = Set<UInt32>()
        var out: [UInt32] = []
        for u in uids {
            for m in threadMembers(of: u) where seen.insert(m).inserted { out.append(m) }
        }
        return out
    }

    /// Overskriften over lista.
    var listTitle: String {
        if smartViewActive, let sv = smartView { return sv.title }
        return unified ? "Alle innbokser" : selectedFolder.displayName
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
        if source == selectedFolder {
            // Gjelder også «Alle innbokser», der hver e-post flyttes i sin egen konto.
            if source.kind == .trash && kind == .trash {
                errorMessage = "E-posten ligger allerede i «Slettede elementer». Den slettes for godt av Gmail etter 30 dager."
                return false
            }
            return await move(uids: [uid], missing: missing ?? "Fant ikke mappen på serveren.") { self.folder(kind, for: $0) }
        }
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
        if let a = assessmentCache[m.uid], message(m.uid)?.from == m.from { return a }
        let a = Safety.assess(from: m.from, replyTo: m.replyTo, subject: m.subject, authResults: m.authResults,
                              known: knownSenders, trusted: trustedSenders)
        if message(m.uid)?.from == m.from { assessmentCache[m.uid] = a }
        return a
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
        draft.body = signatureBlock(for: nil)
        draftStatus = nil
        showCompose = true
    }

    func reply(to message: MessageBody? = nil) { startReply(message ?? currentMessage, all: false) }
    func replyAll(to message: MessageBody? = nil) { startReply(message ?? currentMessage, all: true) }

    private func startReply(_ message: MessageBody?, all: Bool) {
        guard let m = message else { return }
        draft = makeReply(to: m, all: all)
        draftStatus = nil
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
        d.inReplyTo = m.messageID
        d.fromEmail = m.accountEmail.isEmpty ? nil : m.accountEmail
        d.body = signatureBlock(for: d.fromEmail)
        var who = MIME.displayName(from: m.from)
        if let date = m.date { who = "\(date.formatted(date: .abbreviated, time: .shortened)) skrev \(who)" } else { who += " skrev" }
        d.quoteText = "\(who):\n\(Self.quote(m))"
        d.quoteHTML = RichText.replyQuote(attribution: "\(who):", html: m.html, plain: m.plainText)
        return d
    }

    func forward(_ message: MessageBody? = nil) {
        guard let m = message ?? currentMessage else { return }
        var d = OutgoingDraft()
        d.subject = Self.prefixed(m.subject, with: "VS:", alternatives: ["vs:", "fw:", "fwd:"])
        var fields: [(String, String)] = [("Fra", m.from)]
        if let date = m.date { fields.append(("Dato", date.formatted(date: .long, time: .shortened))) }
        fields.append(("Emne", m.subject))
        fields.append(("Til", m.to))
        if !m.cc.isEmpty { fields.append(("Kopi", m.cc)) }
        let header = "---------- Videresendt e-post ----------\n" + fields.map { "\($0.0): \($0.1)" }.joined(separator: "\n") + "\n"
        d.attachments = m.attachments.map {
            OutgoingAttachment(filename: $0.filename, mimeType: $0.mimeType, data: $0.data)
        }
        d.fromEmail = m.accountEmail.isEmpty ? nil : m.accountEmail
        d.body = signatureBlock(for: d.fromEmail)
        d.quoteText = header + "\n" + (m.plainText ?? HTMLText.strip(m.html ?? ""))
        d.quoteHTML = RichText.forwardBlock(header: fields, html: m.html, plain: m.plainText)
        draft = d
        draftStatus = nil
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

    /// Sender utkastet i skrivevinduet. Med «Angre sending» venter e-posten noen sekunder først.
    func send() async throws {
        try await queueSend(draft)
        showCompose = false
        draft = OutgoingDraft()
    }

    /// Kontoen utkastet sendes fra.
    func sendingAccount(for d: OutgoingDraft) -> Account? {
        d.fromEmail.flatMap { account(email: $0) } ?? account
    }

    /// Gjør utkastet om til en e-post og sjekker mottakere og vedlegg.
    func outgoing(from d: OutgoingDraft) throws -> OutgoingMessage {
        func list(_ s: String) -> [String] {
            s.split(whereSeparator: { $0 == "," || $0 == ";" })
             .map { MIME.address(from: String($0)) }
             .filter { !$0.isEmpty }
        }
        let total = d.attachments.reduce(0) { $0 + $1.data.count }
        guard total <= OutgoingAttachment.maxTotalBytes else {
            throw MailError.invalidInput("Vedleggene er for store (\(OutgoingAttachment.sizeText(total))). Til sammen kan de være opptil \(OutgoingAttachment.sizeText(OutgoingAttachment.maxTotalBytes)).")
        }
        var msg = OutgoingMessage(to: list(d.to), cc: list(d.cc),
                                  subject: d.subject, body: d.fullText, inReplyTo: d.inReplyTo,
                                  attachments: d.attachments)
        msg.html = d.fullHTML
        msg.sign = d.sign
        msg.encrypt = d.encrypt
        guard !(msg.to + msg.cc).isEmpty else { throw MailError.invalidInput("Legg inn minst én mottaker.") }
        for addr in msg.to + msg.cc where !SMTPClient.isSafeAddress(addr) {
            throw MailError.invalidInput("Ugyldig e-postadresse: \(addr)")
        }
        return msg
    }
}

extension MailStore {
    /// Fjerner en hvilken som helst konto (fra Innstillinger → Kontoer). Passordet slettes fra nøkkelringen.
    func removeAccount(email: String) {
        forgetConnections(email: email)
        if account?.email == email { signOut(); return }
        Keychain.deletePassword(for: email)
        accounts.removeAll { $0.email == email }
        Account.saveAll(accounts)
        watcher.sync(accounts: accounts)
        folderCache[email] = nil
        otherUnreadCounts[email] = nil
        otherInboxUnread[email] = nil
    }

    /// Flytter en konto til en ny plass i lista (sidepanelet, Innstillinger og kontovelgere). Rekkefølgen huskes.
    func moveAccount(email: String, to newIndex: Int) {
        guard let from = accounts.firstIndex(where: { $0.email == email }) else { return }
        let target = max(0, min(newIndex, accounts.count - 1))
        guard from != target else { return }
        let a = accounts.remove(at: from)
        accounts.insert(a, at: target)
        Account.saveAll(accounts)
    }

    /// Flytter en konto ett hakk opp (-1) eller ned (+1).
    func moveAccount(email: String, by offset: Int) {
        guard let i = accounts.firstIndex(where: { $0.email == email }) else { return }
        moveAccount(email: email, to: i + offset)
    }

    /// For List.onMove i Innstillinger → Kontoer.
    func moveAccounts(fromOffsets source: IndexSet, toOffset destination: Int) {
        var list = accounts
        let moving = source.sorted().map { list[$0] }
        for i in source.sorted(by: >) { list.remove(at: i) }
        let insertAt = destination - source.filter { $0 < destination }.count
        list.insert(contentsOf: moving, at: max(0, min(insertAt, list.count)))
        guard list.map(\.email) != accounts.map(\.email) else { return }
        accounts = list
        Account.saveAll(accounts)
    }

    static let accountDragPrefix = "mailpulse-account\n"

    /// Endrer navnet som vises for mottakerne.
    func setDisplayName(_ name: String, for email: String) {
        guard let i = accounts.firstIndex(where: { $0.email == email }) else { return }
        accounts[i].displayName = name
        Account.saveAll(accounts)
        if account?.email == email { account?.displayName = name }
    }
}

extension MailStore {
    /// Tester innlogging til innkommende (IMAP) og utgående (SMTP) server. Lagrer ingenting.
    func testAccount(_ a: Account, password: String) async throws {
        let client = try await IMAPClient.connectDedicated(account: a, password: password)
        await client.reallyLogout()
        do {
            try await SMTPClient.testLogin(account: a, password: password)
        } catch {
            throw MailError.server("Innkommende e-post virker, men sending feilet: \(error.localizedDescription)")
        }
    }

    /// Lagrer endringer i en konto (adresse, brukernavn, servere, passord). Testes først.
    /// `password` nil = behold det lagrede passordet.
    func updateAccount(old: Account, new: Account, password: String?) async throws {
        let pw = try password ?? Keychain.password(for: old.email)
        try await testAccount(new, password: pw)
        if new.email != old.email {
            try Keychain.savePassword(pw, for: new.email)
            Keychain.deletePassword(for: old.email)
        } else if password != nil {
            try Keychain.savePassword(pw, for: new.email)
        }
        forgetConnections(email: old.email)
        guard let i = accounts.firstIndex(where: { $0.email == old.email }) else { return }
        var updated = new
        updated.signature = accounts[i].signature
        accounts[i] = updated
        Account.saveAll(accounts)
        // Start overvåkingen av ny e-post på nytt med de nye innstillingene.
        watcher.sync(accounts: accounts.filter { $0.email != old.email && $0.email != new.email })
        watcher.sync(accounts: accounts)
        if account?.email == old.email {
            account = updated
            UserDefaults.standard.set(updated.email, forKey: Account.activeKey)
            loadedFolders = false
            await refresh()
        }
    }
}
