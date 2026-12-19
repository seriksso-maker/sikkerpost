import Foundation

// MARK: - Gjenbruk av IMAP-forbindelser

/// Ledige, innloggede IMAP-forbindelser som kan brukes om igjen.
///
/// Før ble det koblet opp på nytt (TLS + innlogging) for hvert klikk, og det tar ofte et halvt
/// sekund eller mer. Nå legges forbindelsen tilbake her etter bruk og hentes igjen neste gang.
/// Alt ligger bare i minnet, og forbindelsene lukkes etter noen minutter uten bruk.
actor IMAPPool {
    static let shared = IMAPPool()

    /// Hvor lenge en ledig forbindelse beholdes. Serverne kobler selv fra etter ca. 30 minutter.
    private let maxIdle: TimeInterval = 4 * 60
    /// Høyst så mange ledige forbindelser per konto (Gmail tillater 15 samtidige).
    private let maxPerAccount = 3

    private struct Entry {
        let client: IMAPClient
        let since: Date
        /// Mappen forbindelsen står i.
        let mailbox: String?
    }
    private var idle: [String: [Entry]] = [:]
    private var sweeper: Task<Void, Never>?

    /// Tar en ledig forbindelse, eller nil. Helst en som allerede står i `mailbox`, ellers den sist brukte.
    func take(_ key: String, mailbox: String? = nil) -> IMAPClient? {
        prune()
        guard var list = idle[key], !list.isEmpty else { return nil }
        let index = mailbox.flatMap { m in list.lastIndex { $0.mailbox == m } } ?? (list.count - 1)
        let entry = list.remove(at: index)
        idle[key] = list.isEmpty ? nil : list
        return entry.client
    }

    /// Legger en forbindelse tilbake. Er det fullt, kobles den eldste fra.
    func put(_ client: IMAPClient, key: String, mailbox: String? = nil) {
        guard !client.isBroken else { return }
        var list = idle[key] ?? []
        guard !list.contains(where: { $0.client === client }) else { return }
        list.append(Entry(client: client, since: Date(), mailbox: mailbox))
        while list.count > maxPerAccount {
            let old = list.removeFirst().client
            Task { await old.reallyLogout() }
        }
        idle[key] = list
        startSweeper()
    }

    /// Kobler fra alle ledige forbindelser til en konto (når kontoen fjernes).
    func drop(email: String) {
        let prefix = email.lowercased() + "#"
        for key in idle.keys where key.hasPrefix(prefix) {
            for e in idle[key] ?? [] { Task { await e.client.reallyLogout() } }
            idle[key] = nil
        }
    }

    /// Kobler fra alt (når appen avsluttes).
    func dropAll() async {
        let all = idle.values.flatMap { $0 }
        idle = [:]
        for e in all { await e.client.reallyLogout() }
    }

    private func prune() {
        let limit = Date().addingTimeInterval(-maxIdle)
        for (key, list) in idle {
            let keep = list.filter { $0.since > limit && !$0.client.isBroken }
            for e in list where !keep.contains(where: { $0.client === e.client }) {
                Task { await e.client.reallyLogout() }
            }
            idle[key] = keep.isEmpty ? nil : keep
        }
    }

    /// Rydder bort gamle forbindelser i bakgrunnen, så de ikke blir liggende åpne.
    private func startSweeper() {
        guard sweeper == nil else { return }
        sweeper = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let self else { return }
                if await self.sweep() { return }
            }
        }
    }

    /// Returnerer true når alt er ryddet bort og feieren kan stoppe.
    private func sweep() -> Bool {
        prune()
        if idle.isEmpty {
            sweeper = nil
            return true
        }
        return false
    }
}

// MARK: - E-post som allerede er hentet

/// De siste e-postene som er åpnet eller hentet på forhånd, så de vises med en gang.
/// Holdes bare i minnet (ingenting lagres på disken), og tømmes når appen lukkes.
@MainActor
final class MessageCache {
    static let shared = MessageCache()

    private let maxCount = 40
    /// Store e-poster (med vedlegg) tar mye minne og legges ikke i bufferen.
    static let maxBytes = 8 * 1024 * 1024

    private var bodies: [String: MessageBody] = [:]
    private var order: [String] = []
    /// Samlet størrelse i minnet. Før kunne 40 store e-poster med vedlegg bli flere hundre MB.
    private var totalBytes = 0
    private let maxTotalBytes = 48 * 1024 * 1024

    private static func bytes(_ b: MessageBody) -> Int {
        b.attachments.reduce(0) { $0 + $1.size } + (b.html?.utf8.count ?? 0) + (b.plainText?.utf8.count ?? 0)
    }

    static func key(_ email: String, _ folder: String, _ uid: UInt32) -> String {
        "\(email.lowercased())|\(folder)|\(uid)"
    }

    func get(_ key: String) -> MessageBody? {
        guard let body = bodies[key] else { return nil }
        if let i = order.firstIndex(of: key) { order.remove(at: i) }
        order.append(key)
        return body
    }

    func contains(_ key: String) -> Bool { bodies[key] != nil }

    func put(_ body: MessageBody, for key: String) {
        guard body.attachments.reduce(0, { $0 + $1.size }) <= Self.maxBytes else { return }
        // Kryptert e-post holdes ikke dekryptert lenger enn nødvendig.
        guard body.security?.encrypted != true else { return }
        if let old = bodies[key] { totalBytes -= Self.bytes(old) } else { order.append(key) }
        bodies[key] = body
        totalBytes += Self.bytes(body)
        while order.count > maxCount || (totalBytes > maxTotalBytes && order.count > 1) {
            if let old = bodies.removeValue(forKey: order.removeFirst()) { totalBytes -= Self.bytes(old) }
        }
    }

    /// Glemmer alt fra en konto (når kontoen fjernes).
    func removeAll(email: String) {
        let prefix = email.lowercased() + "|"
        order.removeAll { $0.hasPrefix(prefix) }
        bodies = bodies.filter { !$0.key.hasPrefix(prefix) }
        totalBytes = bodies.values.reduce(0) { $0 + Self.bytes($1) }
    }
}

// MARK: - Raskere liste

/// Alt som avgjør hvilke rader som vises. Er det likt som sist, brukes forrige utregning.
struct VisibleKey: Equatable {
    let version: Int
    let query: String
    let unreadOnly: Bool
    let category: MailCategory?
    let selected: UInt32?
    let threads: Bool
    let smart: SmartView?
    let sort: ListSort
    let followUps: Int
}

extension MailStore {
    /// Glemmer utregnede rader, kategorier og vurderinger (kalles når lista eller avsenderlistene endres).
    func invalidateListCaches() {
        listVersion &+= 1
        visibleCache = nil
        categoryCache = [:]
        assessmentCache = [:]
        priorityCache = [:]
    }

    /// Kobler fra og glemmer alt i minnet for en konto som fjernes.
    func forgetConnections(email: String) {
        Task { await IMAPPool.shared.drop(email: email) }
        MessageCache.shared.removeAll(email: email)
        let prefix = email.lowercased() + "|"
        folderMessages = folderMessages.filter { !$0.key.hasPrefix(prefix) }
    }

    /// Husker lista i mappen som vises (kalles hver gang lista endres, også når noe flyttes eller leses).
    func rememberFolderList() {
        guard !unified, aiFilter == nil, !messages.isEmpty, let email = account?.email else { return }
        folderMessages[folderKey(email, selectedFolder.path)] = messages
    }

    /// Nøkkelen for lista i en mappe.
    func folderKey(_ email: String, _ path: String) -> String {
        email.lowercased() + "|" + path
    }
}

// MARK: - Åpne e-post raskt

extension MailStore {
    /// Henter en hel e-post: fra minnet hvis den er hentet før, ellers fra serveren (og merkes da som lest).
    /// Kommer den fra minnet og er ulest, merkes den som lest på serveren i bakgrunnen.
    func loadBody(account acc: Account, path: String, serverUID: UInt32, unread: Bool) async throws -> MessageBody {
        let key = MessageCache.key(acc.email, path, serverUID)
        if let cached = MessageCache.shared.get(key) {
            if unread {
                Task { [weak self] in
                    _ = await self?.withClient(acc) { try await $0.setFlag("\\Seen", on: true, uids: [serverUID], in: path) }
                }
            }
            return cached
        }
        let client = try await IMAPClient.connect(account: acc, password: try Keychain.password(for: acc.email), mailbox: path)
        let body = try await client.fetchMessage(uid: serverUID, mailbox: path)
        await client.logout()
        MessageCache.shared.put(body, for: key)
        return body
    }

    /// Henter e-postene rett under (og over) den som er åpnet, så de vises med en gang når du går videre.
    /// De merkes ikke som lest. Store e-poster og kryptert e-post hoppes over.
    func prefetchAround(_ uid: UInt32) {
        prefetchTask?.cancel()
        let list = visibleMessages
        guard let i = list.firstIndex(where: { $0.uid == rowUID(for: uid) }) else { return }
        var jobs: [(Account, String, UInt32, String)] = []
        for j in [i + 1, i + 2, i - 1, i + 3] where list.indices.contains(j) {
            let m = list[j]
            guard m.size <= MessageCache.maxBytes, let loc = location(of: m.uid) else { continue }
            let (acc, path, serverUID) = loc
            let key = MessageCache.key(acc.email, path, serverUID)
            if !MessageCache.shared.contains(key) { jobs.append((acc, path, serverUID, key)) }
        }
        guard !jobs.isEmpty else { return }
        prefetchTask = Task { [weak self] in
            // Litt pause, så det ikke hentes for hver e-post når du blar fort med piltastene.
            try? await Task.sleep(nanoseconds: 400_000_000)
            for (acc, path, serverUID, key) in jobs {
                guard !Task.isCancelled, self != nil, let pw = try? Keychain.password(for: acc.email) else { return }
                if MessageCache.shared.contains(key) { continue }
                if let body = await Self.prefetchBody(account: acc, password: pw, path: path, serverUID: serverUID) {
                    MessageCache.shared.put(body, for: key)
                }
            }
        }
    }

    nonisolated static func prefetchBody(account: Account, password: String, path: String, serverUID: UInt32) async -> MessageBody? {
        guard let client = try? await IMAPClient.connect(account: account, password: password, mailbox: path) else { return nil }
        let body = try? await client.prefetchMessage(uid: serverUID, mailbox: path)
        await client.logout()
        return body
    }
}

// MARK: - Tall til oversikten

/// Det tallene i oversikten og kategorilinja avhenger av. Er det uendret, brukes forrige svar.
struct DerivedKey: Equatable {
    let version: Int
    let followUps: Int
    let folder: String
    let unified: Bool
    let searching: Bool
    let threads: Bool
}

extension MailStore {
    /// Regner ut en verdi bare når lista (eller noe den avhenger av) er endret siden sist.
    /// Oversikten tegnes på nytt ved hver lille endring i appen, så dette sparer mye arbeid.
    func memoized<T>(_ name: String, _ compute: () -> T) -> T {
        let key = DerivedKey(version: listVersion, followUps: FollowUpStore.shared.version,
                             folder: selectedFolder.path, unified: unified, searching: aiFilter != nil,
                             threads: threadsEnabled)
        if let hit = derivedCache[name], hit.key == key, let value = hit.value as? T { return value }
        let value = compute()
        derivedCache[name] = (key, value)
        return value
    }
}

// MARK: - Utregninger for en åpen e-post

/// Det som regnes ut fra selve e-postteksten (ren tekst, blokkerte bilder, foreslåtte handlinger).
///
/// Lesefeltet tegnes på nytt mange ganger mens du klikker rundt (hver gang noe i appen endres).
/// Før ble hele HTML-en gjennomsøkt med regulære uttrykk og datodetektor hver gang. Nå gjøres det
/// én gang per e-post og huskes i minnet (bare de siste e-postene, ingenting på disken).
@MainActor
enum MessageAnalysis {
    private static var texts: [String: String] = [:]
    private static var blocked: [String: Int] = [:]
    private static var actionLists: [String: [SuggestedAction]] = [:]
    private static let maxEntries = 60

    /// Hva som skiller én e-post fra en annen. Lengdene er med i tilfelle Message-ID mangler eller er lik.
    private static func key(_ m: MessageBody) -> String {
        "\(m.accountEmail.lowercased())|\(m.messageID)|\(m.subject)|\(m.date?.timeIntervalSince1970 ?? 0)|\(m.html?.utf8.count ?? -1)|\(m.plainText?.utf8.count ?? -1)"
    }

    private static func trim<V>(_ dict: inout [String: V]) {
        if dict.count > maxEntries { dict.removeAll(keepingCapacity: true) }
    }

    /// E-posten som ren tekst (fra HTML hvis den ikke har en tekstdel).
    static func text(of m: MessageBody) -> String {
        if let t = m.plainText { return t }
        let k = key(m)
        if let t = texts[k] { return t }
        let t = HTMLText.strip(m.html ?? "")
        trim(&texts)
        texts[k] = t
        return t
    }

    /// Antall bilder og annet fra internett som er stoppet.
    static func blockedImages(in m: MessageBody) -> Int {
        guard let html = m.html, !html.isEmpty else { return 0 }
        let k = key(m)
        if let n = blocked[k] { return n }
        let n = Safety.blockedRemoteContent(in: html)
        trim(&blocked)
        blocked[k] = n
        return n
    }

    /// Foreslåtte handlinger (kalender, påminnelse, forfall …).
    static func actions(for m: MessageBody, category: MailCategory?) -> [SuggestedAction] {
        let k = key(m) + "|\(category.map { "\($0)" } ?? "-")"
        if let a = actionLists[k] { return a }
        let a = ActionFinder.actions(for: m, category: category)
        trim(&actionLists)
        actionLists[k] = a
        return a
    }
}

// MARK: - Utkastet i skrivevinduet

/// Utkastet som skrives nå. Ligger utenfor MailStore med vilje: før tegnet hele hovedvinduet
/// (lista, lesefeltet og sidepanelet) seg på nytt for hvert tastetrykk i skrivevinduet.
/// Nå er det bare skrivevinduet som følger med på utkastet.
@MainActor
final class DraftModel: ObservableObject {
    static let shared = DraftModel()
    @Published var draft = MailStore.OutgoingDraft()
}

// MARK: - Hvilke mapper som telles

extension MailFolder {
    /// Mappene vi spør serveren om antall uleste i. Sendt, Utkast, Papirkurv, Stjernemerket og
    /// arkivet hoppes over: tallene der sier lite, og i Gmail er «Alle e-poster» og «Stjernemerket»
    /// enorme mapper der hver STATUS tar lang tid. Det gjøres etter hver handling og hver henting.
    static func countable(_ folders: [MailFolder]) -> [String] {
        folders.filter { !uncounted.contains($0.kind) }.map(\.path)
    }

    private static let uncounted: Set<MailFolder.Kind> = [.sent, .drafts, .trash, .flagged, .archive]
}
