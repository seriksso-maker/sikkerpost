import Foundation

/// Samler e-poster i samtaler (tråder).
/// Rekkefølge: Gmails tråd-ID, så Message-ID / In-Reply-To / References, og til slutt
/// samme emne uten «Re:», «SV:» osv. (bare for svar, så to ulike «Faktura» ikke slås sammen).
enum MessageThreads {

    struct Result {
        /// Hver e-post (uid i lista) → samtalens representant (den nyeste e-posten).
        var rep: [UInt32: UInt32] = [:]
        /// Representant → alle e-postene i samtalen, nyeste først.
        var members: [UInt32: [UInt32]] = [:]
    }

    static func build(_ messages: [MessageSummary]) -> Result {
        let n = messages.count
        guard n > 0 else { return Result() }
        var parent = Array(0..<n)
        func find(_ i: Int) -> Int {
            var i = i
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[rb] = ra }
        }

        var byGmail: [String: Int] = [:]
        var byID: [String: Int] = [:]
        for (i, m) in messages.enumerated() {
            if let t = m.gmThreadID {
                let key = m.accountEmail + "|" + String(t)
                if let j = byGmail[key] { union(j, i) } else { byGmail[key] = i }
            }
            for id in ids(in: m.messageID) {
                byID[m.accountEmail + "|" + id] = i
            }
        }
        for (i, m) in messages.enumerated() {
            for id in ids(in: m.inReplyTo + " " + m.references) {
                if let j = byID[m.accountEmail + "|" + id] { union(j, i) }
            }
        }
        // Emne som reserve, når serveren ikke har Gmails tråd-ID.
        var bySubject: [String: Int] = [:]
        for (i, m) in messages.enumerated() where m.gmThreadID == nil {
            let subject = normalizedSubject(m.subject)
            guard subject.count >= 3 else { continue }
            let key = m.accountEmail + "|" + subject
            if let j = bySubject[key] {
                if isReply(m) || isReply(messages[j]) { union(j, i) }
            } else {
                bySubject[key] = i
            }
        }

        var groups: [Int: [Int]] = [:]
        for i in 0..<n { groups[find(i), default: []].append(i) }
        var result = Result()
        for (_, list) in groups {
            // Nyeste først: etter dato, ellers rekkefølgen i lista (som allerede er nyeste først).
            let sorted = list.sorted { a, b in
                let da = messages[a].date ?? .distantPast, db = messages[b].date ?? .distantPast
                return da != db ? da > db : a < b
            }
            let uids = sorted.map { messages[$0].uid }
            let rep = uids[0]
            result.members[rep] = uids
            for u in uids { result.rep[u] = rep }
        }
        return result
    }

    /// Alle <id>-er i et Message-ID-, In-Reply-To- eller References-hode.
    static func ids(in header: String) -> [String] {
        var out: [String] = []
        var rest = Substring(header)
        while let open = rest.firstIndex(of: "<"), let close = rest[open...].firstIndex(of: ">") {
            let id = rest[open...close]
            if id.count > 2 { out.append(String(id).lowercased()) }
            rest = rest[rest.index(after: close)...]
        }
        return out
    }

    private static let prefixes = ["re:", "sv:", "aw:", "fw:", "fwd:", "vs:", "wg:", "tr:", "vb:"]

    static func normalizedSubject(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces).lowercased()
        var changed = true
        while changed {
            changed = false
            for p in prefixes where t.hasPrefix(p) {
                t = String(t.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
                changed = true
            }
            // «Re[2]:» og «[Ekstern] Re:» o.l.
            if t.hasPrefix("re["), let close = t.firstIndex(of: ":") {
                t = String(t[t.index(after: close)...]).trimmingCharacters(in: .whitespaces)
                changed = true
            }
        }
        return t == "(uten emne)" ? "" : t
    }

    static func isReply(_ m: MessageSummary) -> Bool {
        if !m.inReplyTo.isEmpty || !m.references.isEmpty { return true }
        let lower = m.subject.lowercased()
        return prefixes.contains { lower.hasPrefix($0) }
    }
}

/// Én e-post i samtalen som vises i lesefeltet. Kan også ligge i en annen mappe (f.eks. Sendt).
struct ConversationItem: Identifiable, Hashable {
    let accountEmail: String
    let folderPath: String
    let serverUID: UInt32
    /// Nøkkelen i lista, hvis e-posten også vises der.
    let listUID: UInt32?
    var summary: MessageSummary
    var id: String { "\(accountEmail)|\(folderPath)|\(serverUID)" }
}

// MARK: - Samtale i lesefeltet og «Alle innbokser»

extension MailStore {

    /// E-postene i samtalen som allerede ligger i lista, eldste først.
    func localConversation(for uid: UInt32) -> [ConversationItem] {
        guard threadsEnabled else { return [] }
        return threadMembers(of: uid).reversed().compactMap { u in
            guard let m = message(u), let loc = location(of: u) else { return nil }
            return ConversationItem(accountEmail: loc.0.email, folderPath: loc.1, serverUID: loc.2, listUID: u, summary: m)
        }
    }

    /// Henter resten av samtalen fra serveren: i Gmail fra «Alle e-poster» (med dine svar),
    /// ellers dine svar fra «Sendte elementer». Feiler det, vises bare det som er i lista.
    func extendConversation(for uid: UInt32) async {
        guard let anchor = message(uid), let loc = location(of: uid) else { return }
        let acc = loc.0
        let local = conversation
        // Nyhetsbrev og varsler uten samtale har ingen svar fra deg: ikke spør serveren.
        if anchor.isBulk && local.count <= 1 { return }
        var extra: [MessageSummary] = []
        var extraFolder = ""
        let gmThread = anchor.gmThreadID ?? local.compactMap(\.summary.gmThreadID).first
        let threadKey = gmThread.map { "t\($0)" } ?? (anchor.messageID.isEmpty ? "u\(loc.1)|\(loc.2)" : anchor.messageID)
        let cacheKey = acc.email.lowercased() + "|" + threadKey
        if let hit = conversationExtras[cacheKey], Date().timeIntervalSince(hit.date) < 300 {
            // Hentet for under fem minutter siden.
            extra = hit.list
            extraFolder = hit.folder
        } else { do {
            let gmailAll = gmThread != nil ? folder(.archive, for: acc) : nil
            let sentFolder = folder(.sent, for: acc)
            // Helst en forbindelse som allerede står i riktig mappe (en SELECT i «Alle e-poster» er treg).
            let client = try await IMAPClient.connect(account: acc, password: try Keychain.password(for: acc.email),
                                                      mailbox: gmailAll?.path ?? sentFolder?.path)
            defer { Task { await client.logout() } }
            if let thread = gmThread, let all = gmailAll {
                extraFolder = all.path
                let uids = try await client.searchGmailThread(thread, in: all.path)
                extra = try await client.fetchSummaries(mailbox: all.path, uids: Array(uids.sorted().suffix(40)))
            } else if let sent = folder(.sent, for: acc), sent.path != loc.1 {
                extraFolder = sent.path
                var ids: [String] = []
                for item in local {
                    for id in MessageThreads.ids(in: item.summary.messageID + " " + item.summary.inReplyTo + " " + item.summary.references)
                    where !ids.contains(id) {
                        ids.append(id)
                    }
                }
                var found = Set<UInt32>()
                for id in ids.prefix(8) {
                    let terms = [IMAPClient.SearchTerm(key: "OR"), IMAPClient.SearchTerm(key: "OR"),
                                 IMAPClient.SearchTerm(key: "HEADER MESSAGE-ID", value: id),
                                 IMAPClient.SearchTerm(key: "HEADER REFERENCES", value: id),
                                 IMAPClient.SearchTerm(key: "HEADER IN-REPLY-TO", value: id)]
                    found.formUnion(try await client.searchUIDs(sent.path, terms: terms))
                }
                if !found.isEmpty {
                    extra = try await client.fetchSummaries(mailbox: sent.path, uids: Array(found.sorted().suffix(30)))
                }
            }
            if conversationExtras.count > 200 { conversationExtras.removeAll() }
            conversationExtras[cacheKey] = (Date(), extraFolder, extra)
        } catch {
            return
        } }
        // Brukeren kan ha valgt en annen e-post imens.
        guard selectedUID == uid, !extra.isEmpty else { return }
        var items = conversation
        let knownIDs = Set(items.flatMap { MessageThreads.ids(in: $0.summary.messageID) })
        for var m in extra {
            let ids = MessageThreads.ids(in: m.messageID)
            if !ids.isEmpty && ids.allSatisfy({ knownIDs.contains($0) }) { continue }
            m.accountEmail = acc.email
            m.folderPath = extraFolder
            let item = ConversationItem(accountEmail: acc.email, folderPath: extraFolder, serverUID: m.uid, listUID: nil, summary: m)
            if !items.contains(where: { $0.id == item.id }) { items.append(item) }
        }
        items.sort { ($0.summary.date ?? .distantPast) < ($1.summary.date ?? .distantPast) }
        conversation = items
    }

    /// Viser en annen e-post fra samtalen i lesefeltet.
    func focusConversation(_ item: ConversationItem) async {
        guard item.id != conversationFocus, let acc = account(email: item.accountEmail) else { return }
        conversationFocus = item.id
        isLoadingMessage = true
        currentMessage = nil
        defer { if conversationFocus == item.id { isLoadingMessage = false } }
        do {
            let client = try await IMAPClient.connect(account: acc, password: try Keychain.password(for: acc.email))
            var body = try await client.fetchMessage(uid: item.serverUID, mailbox: item.folderPath)
            await client.logout()
            guard conversationFocus == item.id else { return }
            body.accountEmail = acc.email
            currentMessage = body
            if let i = conversation.firstIndex(where: { $0.id == item.id }), !conversation[i].summary.seen {
                conversation[i].summary.seen = true
                if let u = item.listUID, let j = messages.firstIndex(where: { $0.uid == u }), !messages[j].seen {
                    messages[j].seen = true
                    markedRead(email: acc.email, path: item.folderPath)
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Alle innbokser

    /// Antall uleste i alle innboksene til sammen.
    var allInboxesUnread: Int { inboxUnread + otherInboxUnread.values.reduce(0, +) }

    func showUnified(unreadOnly: Bool = false) async {
        self.unreadOnly = unreadOnly
        smartView = nil
        guard !unified else { return }
        unified = true
        aiFilter = nil
        searchText = ""
        messages = []
        selectedUID = nil
        currentMessage = nil
        conversation = []
        MessageWindows.closeAll()
        selectedFolder = folders.first { $0.kind == .inbox } ?? .inbox
        await refresh()
    }

    private func unifiedKey(_ email: String, _ uid: UInt32) -> UInt32 {
        let key = email + "|" + String(uid)
        if let k = unifiedKeys[key] { return k }
        let k = nextUnifiedKey
        nextUnifiedKey += 1
        unifiedKeys[key] = k
        return k
    }

    /// Henter de nyeste e-postene fra innboksen i hver konto og blander dem etter dato.
    /// Alle kontoene hentes samtidig.
    func refreshUnified() async {
        isLoading = true
        defer { isLoading = false }
        let jobs = accounts.map { a in (a, Result { try Keychain.password(for: a.email) }, folderCache[a.email] ?? []) }
        let results = await withTaskGroup(of: (Int, Result<UnifiedFetch, Error>).self) { group in
            for (i, job) in jobs.enumerated() {
                group.addTask { (i, await Self.fetchUnifiedInbox(account: job.0, password: job.1, known: job.2)) }
            }
            var out: [(Int, Result<UnifiedFetch, Error>)] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }
        }
        guard unified else { return }   // brukeren har gått til en annen mappe imens
        var all: [MessageSummary] = []
        var failed: [String] = []
        for (i, result) in results {
            let a = jobs[i].0
            switch result {
            case .failure(let error):
                failed.append("\(a.email): \(error.localizedDescription)")
            case .success(let fetched):
                if let list = fetched.folders {
                    folderCache[a.email] = list
                    if a.email == account?.email && !loadedFolders {
                        folders = list
                        loadedFolders = true
                    }
                }
                var list = fetched.messages
                for i in list.indices {
                    list[i].accountEmail = a.email
                    list[i].folderPath = fetched.inbox
                    list[i].serverUID = list[i].uid
                    list[i].uid = unifiedKey(a.email, list[i].uid)
                }
                all += list
                if a.email == account?.email {
                    unreadCounts = fetched.counts
                    inboxUnread = fetched.counts[fetched.inbox] ?? 0
                } else {
                    otherUnreadCounts[a.email] = fetched.counts
                    otherInboxUnread[a.email] = fetched.counts[fetched.inbox] ?? 0
                }
            }
        }
        messages = all.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        let present = Set(messages.map(\.uid))
        if !selection.isSubset(of: present) { selection = selection.intersection(present) }
        if !failed.isEmpty {
            errorMessage = "Kunne ikke hente e-post fra:\n" + failed.joined(separator: "\n")
        }
    }
}

/// Det som hentes fra én konto til «Alle innbokser».
struct UnifiedFetch {
    var folders: [MailFolder]?
    var inbox: String
    var messages: [MessageSummary]
    var counts: [String: Int]
}

extension MailStore {
    /// Innboksen og antall uleste for én konto (kjøres utenfor hovedtråden, for flere kontoer samtidig).
    nonisolated static func fetchUnifiedInbox(account a: Account, password: Result<String, Error>,
                                              known: [MailFolder]) async -> Result<UnifiedFetch, Error> {
        do {
            let client = try await IMAPClient.connect(account: a, password: try password.get())
            var listed: [MailFolder]?
            if known.isEmpty, let list = try? await client.listFolders(), !list.isEmpty { listed = list }
            let all = listed ?? known
            let inbox = all.first { $0.kind == .inbox }?.path ?? "INBOX"
            let messages = try await client.fetchRecent(mailbox: inbox, count: 40)
            let counts = (try? await client.unseenCounts(MailFolder.countable(all.isEmpty ? [.inbox] : all))) ?? [:]
            await client.logout()
            return .success(UnifiedFetch(folders: listed, inbox: inbox, messages: messages, counts: counts))
        } catch {
            return .failure(error)
        }
    }
}
