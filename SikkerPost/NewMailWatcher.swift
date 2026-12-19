import Foundation
import AppKit
import UserNotifications

/// Varsler i macOS sitt varselsenter.
enum Notifier {
    static var enabled: Bool {
        (UserDefaults.standard.object(forKey: "notify.v1") as? Bool) ?? true
    }

    static func requestPermission() {
        guard enabled else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    /// Viser et varsel. Klikk på varselet åpner e-posten (når `uid` er oppgitt).
    static func post(title: String, body: String, accountEmail: String, uid: UInt32?, folder: String?) {
        guard enabled else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = accountEmail
        var info: [String: Any] = ["account": accountEmail]
        if let uid { info["uid"] = Int(uid) }
        if let folder { info["folder"] = folder }
        content.userInfo = info
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

/// Holder én forbindelse åpen per konto og venter på ny e-post i innboksen (IMAP IDLE).
/// Serveren sier fra med en gang noe kommer. Uten IDLE sjekkes det hvert 2. minutt.
@MainActor
final class NewMailWatcher {
    weak var store: MailStore?
    private var tasks: [String: Task<Void, Never>] = [:]
    private var clients: [String: IMAPClient] = [:]
    /// UID-en neste nye e-post får, per konto. Alt med lavere UID er sett før.
    private var nextUID: [String: UInt32] = [:]
    /// Adresser du har sendt e-post til, per konto (fra «Sendt»). Brukes av spamfilteret.
    var knownSenders: [String: Set<String>] = [:]
    /// Søppelpost-mappen per konto.
    private var junkPaths: [String: String] = [:]

    /// Starter overvåking for nye kontoer og stopper den for fjernede.
    func sync(accounts: [Account]) {
        let emails = Set(accounts.map(\.email))
        for (email, task) in tasks where !emails.contains(email) {
            task.cancel()
            clients[email]?.forceClose()
            tasks[email] = nil
            clients[email] = nil
            nextUID[email] = nil
        }
        for a in accounts where tasks[a.email] == nil {
            tasks[a.email] = Task { @MainActor [weak self] in await self?.run(a) }
        }
        if !accounts.isEmpty { Notifier.requestPermission() }
    }

    private func run(_ account: Account) async {
        var delay: UInt64 = 10
        // Vent litt ved oppstart, så innboksen du ser på hentes først (vakten lager egne forbindelser,
        // leser Sendt-mappen og kan trene spamfilteret, og det konkurrerer om nettet).
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        while !Task.isCancelled {
            do {
                // Egen forbindelse (ikke fra bassenget), siden den står og venter på ny e-post hele tiden.
                let client = try await IMAPClient.connectDedicated(account: account, password: try Keychain.password(for: account.email))
                clients[account.email] = client
                let canIdle = await client.supportsIdle()
                delay = 10
                await prepareSpamFilter(account, client: client)
                while !Task.isCancelled {
                    let next = try await client.uidNext("INBOX")
                    try await handle(account, next: next, client: client)
                    if canIdle {
                        // Serverne kobler fra etter 30 min uten aktivitet, så vi fornyer før det.
                        _ = try await client.idle(seconds: 24 * 60)
                    } else {
                        try await Task.sleep(nanoseconds: 120_000_000_000)
                    }
                }
                await client.logout()
            } catch {
                clients[account.email]?.forceClose()
                clients[account.email] = nil
                // Ny tilkobling etter en pause som øker ved gjentatte feil (maks 5 min).
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                delay = min(delay * 2, 300)
            }
        }
    }

    private func handle(_ account: Account, next: UInt32, client: IMAPClient) async throws {
        guard let previous = nextUID[account.email] else {
            nextUID[account.email] = next   // første gang: det som ligger der fra før er ikke nytt
            // … men spam som kom mens appen var lukket, flyttes likevel.
            await catchUpSpam(account, next: next, client: client)
            return
        }
        guard next > previous else { return }
        nextUID[account.email] = next
        let first = max(previous, next > 20 ? next - 20 : 1)
        let summaries = try await client.fetchSummaries(mailbox: "INBOX", uids: Array(first..<next))
        let unseen = summaries.filter { !$0.seen && $0.uid >= previous }
        // Spam flyttes før det varsles, så du ikke får varsel om den.
        var fresh = await removeSpam(unseen, from: account, client: client)
        SpamFilter.shared.setWatermark(next, for: account.email)
        // Reglene dine («flytt alt fra X til Y»). Det som flyttes eller merkes lest, varsles ikke.
        let rules = RuleStore.shared.rules(for: account.email)
        if !rules.isEmpty, !fresh.isEmpty, let store {
            let outcome = await RuleRunner.apply(rules, to: fresh, inbox: "INBOX", client: client) {
                store.folderDisplayName($0, account: account.email)
            }
            store.rulesWereApplied(outcome, in: account)
            fresh = fresh.filter { !outcome.moved.contains($0.uid) && !outcome.markedRead.contains($0.uid) }
        }
        guard !fresh.isEmpty else { return }
        store?.newMailArrived(in: account, count: fresh.count)
        guard !(NSApp.isActive && store?.isShowingInbox(of: account) == true) else { return }
        if fresh.count > 3 {
            Notifier.post(title: "\(fresh.count) nye e-poster", body: account.email,
                          accountEmail: account.email, uid: nil, folder: "INBOX")
        } else {
            for m in fresh.sorted(by: { $0.uid < $1.uid }) {
                let multiple = (store?.accounts.count ?? 1) > 1
                Notifier.post(title: MIME.displayName(from: m.from),
                              body: m.subject + (multiple ? "\n\(account.email)" : ""),
                              accountEmail: account.email, uid: m.uid, folder: "INBOX")
            }
        }
    }
}

// MARK: - Spamfilter

extension NewMailWatcher {
    /// Finner søppelpost-mappen og adressene du har sendt til. Første gang lærer filteret av mappene dine.
    func prepareSpamFilter(_ account: Account, client: IMAPClient) async {
        let key = account.email.lowercased()
        guard let folders = try? await client.listFolders() else { return }
        if let junk = folders.first(where: { $0.kind == .junk }) { junkPaths[key] = junk.path }
        if knownSenders[key] == nil, let sent = folders.first(where: { $0.kind == .sent }),
           let known = try? await client.sentRecipients(sentFolder: sent.path, limit: 300) {
            knownSenders[key] = known
        }
        guard SpamFilter.shared.needsBootstrap(account.email) else { return }
        // Det som ligger i søppelpost er spam; det du har lest i innboksen er (nesten alltid) ikke det.
        if let junk = junkPaths[key], let spam = try? await client.fetchRecent(mailbox: junk, count: 200) {
            SpamFilter.shared.learn(spam, spam: true, rememberSender: false)
        }
        if let inbox = try? await client.fetchRecent(mailbox: "INBOX", count: 200) {
            let known = knownSenders[key] ?? []
            let read = inbox.filter { $0.seen || known.contains(MIME.address(from: $0.from).lowercased()) }
            SpamFilter.shared.learn(read, spam: false, rememberSender: false)
        }
        SpamFilter.shared.markBootstrapped(account.email)
    }

    /// Sjekker uleste e-poster som har kommet siden forrige gang appen var åpen.
    private func catchUpSpam(_ account: Account, next: UInt32, client: IMAPClient) async {
        defer { SpamFilter.shared.setWatermark(next, for: account.email) }
        guard SpamFilter.shared.autoMove else { return }
        var from = SpamFilter.shared.watermark(for: account.email) ?? (next > 100 ? next - 100 : 1)
        if from > next { from = next > 100 ? next - 100 : 1 }   // mappen er nullstilt på serveren
        from = max(from, next > 500 ? next - 500 : 1)
        guard from < next,
              let list = try? await client.fetchSummaries(mailbox: "INBOX", uids: Array(from..<next)) else { return }
        _ = await removeSpam(list.filter { !$0.seen }, from: account, client: client)
    }

    /// Flytter det som er spam til søppelpost. Returnerer resten.
    func removeSpam(_ list: [MessageSummary], from account: Account, client: IMAPClient,
                    force: Bool = false) async -> [MessageSummary] {
        let key = account.email.lowercased()
        guard SpamFilter.shared.autoMove || force, !list.isEmpty, let junk = junkPaths[key], let store else { return list }
        let known = store.knownAddresses(for: account)
        var spam: [(MessageSummary, SpamVerdict)] = []
        for m in list {
            let v = SpamFilter.shared.verdict(for: m, known: known, trusted: store.trustedSenders)
            if v.isSpam { spam.append((m, v)) }
        }
        guard !spam.isEmpty else { return list }
        do {
            try await client.move(uids: spam.map { $0.0.uid }, from: "INBOX", to: junk)
        } catch {
            return list
        }
        let entries = spam.map { m, v in
            SpamLogEntry(accountEmail: account.email, junkPath: junk, messageID: m.messageID,
                         from: m.from, subject: m.subject, reason: v.reason, date: Date(),
                         kind: v.kind, score: v.score)
        }
        store.spamWasMoved(entries, in: account)
        let moved = Set(spam.map { $0.0.uid })
        return list.filter { !moved.contains($0.uid) }
    }

    /// «Sjekk innboksene nå»: ser gjennom de siste `lastCount` e-postene i innboksen. Returnerer antall flyttet.
    func sweep(_ account: Account, lastCount: Int) async -> Int {
        guard let pw = try? Keychain.password(for: account.email),
              let client = try? await IMAPClient.connect(account: account, password: pw) else { return 0 }
        if junkPaths[account.email.lowercased()] == nil { await prepareSpamFilter(account, client: client) }
        var moved = 0
        if let list = try? await client.fetchRecent(mailbox: "INBOX", count: lastCount) {
            moved = list.count - (await removeSpam(list, from: account, client: client, force: true)).count
        }
        await client.logout()
        return moved
    }
}

extension MailStore {
    /// Viser innboksen til denne kontoen nå (eller «Alle innbokser»)?
    func isShowingInbox(of a: Account) -> Bool {
        unified || (account?.email == a.email && selectedFolder.kind == .inbox && aiFilter == nil)
    }

    /// Ny e-post har kommet: oppdater lista hvis den vises, ellers bare tallene.
    func newMailArrived(in a: Account, count: Int) {
        if isShowingInbox(of: a) {
            if !isLoading { Task { await refresh() } }
        } else if a.email == account?.email {
            inboxUnread += count
            let inbox = folder(.inbox)?.path ?? "INBOX"
            unreadCounts[inbox, default: 0] += count
        } else {
            otherInboxUnread[a.email, default: 0] += count
            let inbox = folderCache[a.email]?.first { $0.kind == .inbox }?.path ?? "INBOX"
            otherUnreadCounts[a.email, default: [:]][inbox, default: 0] += count
        }
    }

    /// Klikk på et varsel: vis innboksen til kontoen og åpne e-posten.
    func openFromNotification(accountEmail: String, uid: UInt32?, folder: String?) async {
        NSApp.activate(ignoringOtherApps: true)
        MessageWindows.focusMain()
        guard let a = account(email: accountEmail) else { return }
        if !unified {
            let inbox = (a.email == account?.email ? folders : (folderCache[a.email] ?? []))
                .first { $0.kind == .inbox } ?? .inbox
            if a.email != account?.email {
                await switchAccount(to: a, folder: inbox)
            } else if selectedFolder != inbox {
                await select(folder: inbox)
            } else {
                aiFilter = nil
                await refresh()
            }
        } else {
            await refresh()
        }
        guard let uid else { return }
        if let m = messages.first(where: { $0.realUID == uid && ($0.accountEmail.isEmpty || $0.accountEmail == a.email) }) {
            selectedUID = m.uid
        }
    }
}

/// Tar imot klikk på varsler og passer på at e-post som venter på «Angre» blir sendt før appen avsluttes.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store = MailStore.shared, !store.pendingSends.isEmpty else { return .terminateNow }
        Task { @MainActor in
            await store.flushPendingSends()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let email = info["account"] as? String ?? ""
        let uid = (info["uid"] as? Int).map { UInt32($0) }
        let folder = info["folder"] as? String
        Task { @MainActor in
            await MailStore.shared?.openFromNotification(accountEmail: email, uid: uid, folder: folder)
            completionHandler()
        }
    }
}
