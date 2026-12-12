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
        while !Task.isCancelled {
            do {
                let client = try await IMAPClient.connect(account: account, password: try Keychain.password(for: account.email))
                clients[account.email] = client
                let canIdle = await client.supportsIdle()
                delay = 10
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
            return
        }
        guard next > previous else { return }
        nextUID[account.email] = next
        let first = max(previous, next > 20 ? next - 20 : 1)
        let summaries = try await client.fetchSummaries(mailbox: "INBOX", uids: Array(first..<next))
        let fresh = summaries.filter { !$0.seen && $0.uid >= previous }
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
