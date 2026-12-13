import Foundation
import AppKit

/// En e-post som venter noen sekunder før den sendes, så den kan angres.
struct PendingSend: Identifiable {
    let id = UUID()
    let draft: MailStore.OutgoingDraft
    let account: Account
    let message: OutgoingMessage
    let sendAt: Date
}

/// En e-post som skal sendes senere. Selve e-posten ligger i «Utkast» på serveren;
/// her lagres bare hvor den er og når den skal sendes.
struct ScheduledSend: Codable, Identifiable, Equatable {
    var id = UUID()
    var accountEmail: String
    var sendAt: Date
    var to: [String]
    var subject: String
    var messageID: String
    var folder: String
    var uid: UInt32?
    var lastError: String?
    var retryAfter: Date?

    static let key = "scheduledSends.v1"
    static func load() -> [ScheduledSend] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([ScheduledSend].self, from: data)) ?? []
    }
    static func save(_ list: [ScheduledSend]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key)
    }
}

/// En e-post som er utsatt: ligger i mappen «Utsatt» til tiden er inne, og flyttes så tilbake.
struct Snooze: Codable, Identifiable, Equatable {
    var id = UUID()
    var accountEmail: String
    var messageID: String
    var until: Date
    var subject: String
    var from: String
    var returnTo: String
    var retryAfter: Date?

    static let key = "snoozed.v1"
    static let folderName = "Utsatt"
    static func load() -> [Snooze] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Snooze].self, from: data)) ?? []
    }
    static func save(_ list: [Snooze]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key)
    }
}

/// «Velg tidspunkt …» for å utsette e-poster.
struct SnoozeRequest: Identifiable {
    let id = UUID()
    let uids: [UInt32]
}

/// Ferdige tidspunkter: «Senere i dag», «I morgen tidlig» osv.
enum LaterTimes {
    struct Choice: Identifiable {
        let id: String
        let title: String
        let date: Date
    }

    static func next(hour: Int, weekday: Int? = nil, after: Date = Date()) -> Date {
        var c = DateComponents()
        c.hour = hour
        c.minute = 0
        c.weekday = weekday
        return Calendar.current.nextDate(after: after, matching: c, matchingPolicy: .nextTime) ?? after.addingTimeInterval(86_400)
    }

    /// Valgene for å utsette en e-post.
    static func snoozeChoices(now: Date = Date()) -> [Choice] {
        var list: [Choice] = []
        let hour = Calendar.current.component(.hour, from: now)
        if hour < 17 { list.append(Choice(id: "today", title: "Senere i dag", date: next(hour: 18, after: now))) }
        let tomorrow = Calendar.current.startOfDay(for: now).addingTimeInterval(86_400 + 3_600)
        list.append(Choice(id: "tomorrow", title: "I morgen", date: next(hour: 8, after: tomorrow)))
        let weekday = Calendar.current.component(.weekday, from: now)   // 1 = søndag, 7 = lørdag
        if weekday != 7 && weekday != 1 {
            list.append(Choice(id: "weekend", title: "I helgen", date: next(hour: 9, weekday: 7, after: now)))
        }
        list.append(Choice(id: "nextweek", title: "Neste uke", date: next(hour: 8, weekday: 2, after: now)))
        return list
    }

    /// Valgene for planlagt sending.
    static func sendChoices(now: Date = Date()) -> [Choice] {
        var list: [Choice] = [Choice(id: "08", title: "Kl. 08", date: next(hour: 8, after: now))]
        let tomorrow = Calendar.current.startOfDay(for: now).addingTimeInterval(86_400 + 3_600)
        list.append(Choice(id: "13", title: "I morgen ettermiddag", date: next(hour: 13, after: tomorrow)))
        list.append(Choice(id: "monday", title: "Mandag morgen", date: next(hour: 8, weekday: 2, after: now)))
        return list
    }

    /// «i dag kl. 18:00», «i morgen kl. 08:00», «lørdag kl. 09:00», «24. des. kl. 08:00».
    static func describe(_ date: Date) -> String {
        let cal = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(date) { return "i dag kl. \(time)" }
        if cal.isDateInTomorrow(date) { return "i morgen kl. \(time)" }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: date)).day ?? 99
        let f = DateFormatter()
        f.locale = Locale(identifier: "nb_NO")
        f.dateFormat = days < 7 ? "EEEE" : "d. MMM"
        return "\(f.string(from: date)) kl. \(time)"
    }
}

extension MailStore {

    // MARK: - Bakgrunn: varsler, planlagt sending, utsatt e-post

    func startBackground() {
        guard !backgroundStarted else { return }
        backgroundStarted = true
        watcher.store = self
        watcher.sync(accounts: accounts)
        Task { @MainActor in
            while true {
                await processDue()
                try? await Task.sleep(nanoseconds: 20_000_000_000)
            }
        }
    }

    /// Viser en kort beskjed nederst i vinduet.
    func showToast(_ text: String, actionLabel: String? = nil, action: (() -> Void)? = nil) {
        toast = text
        toastActionLabel = action == nil ? nil : actionLabel
        toastAction = action
        toastTask?.cancel()
        let seconds: UInt64 = action == nil ? 4 : 12
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            if !Task.isCancelled { dismissToast() }
        }
    }

    func dismissToast() {
        toast = nil
        toastActionLabel = nil
        toastAction = nil
    }

    // MARK: - Angre sending

    /// Sekunder du har til å angre (0 = sendes med en gang).
    var undoSeconds: Int {
        (UserDefaults.standard.object(forKey: "undoSend.v1") as? Int) ?? 10
    }

    /// Sender utkastet etter angrefristen. Feil i mottakere og vedlegg meldes med en gang.
    func queueSend(_ d: OutgoingDraft) async throws {
        guard let a = sendingAccount(for: d) else { throw MailError.invalidInput("Ingen konto.") }
        let msg = try outgoing(from: d)
        AddressBook.shared.learnSent(header: d.to + ", " + d.cc)
        let delay = undoSeconds
        if delay <= 0 {
            let raw = try await SMTPClient.send(msg, account: a, password: try Keychain.password(for: a.email))
            await deleteServerDraft(d.id)
            await saveSentCopy(raw, account: a)
            return
        }
        let p = PendingSend(draft: d, account: a, message: msg, sendAt: Date().addingTimeInterval(TimeInterval(delay)))
        pendingSends.append(p)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
            await deliver(p.id)
        }
    }

    /// Angre: e-posten sendes ikke, og skrivevinduet åpnes igjen.
    func undoSend(_ id: UUID) {
        guard let i = pendingSends.firstIndex(where: { $0.id == id }) else { return }
        let p = pendingSends.remove(at: i)
        draft = p.draft
        draftStatus = nil
        showCompose = true
    }

    /// Sender nå i stedet for å vente.
    func deliver(_ id: UUID) async {
        guard let i = pendingSends.firstIndex(where: { $0.id == id }) else { return }
        let p = pendingSends.remove(at: i)
        do {
            let raw = try await SMTPClient.send(p.message, account: p.account, password: try Keychain.password(for: p.account.email))
            showToast("Sendt til \(p.message.to.first ?? "")" + (p.message.to.count + p.message.cc.count > 1 ? " m.fl." : ""))
            await deleteServerDraft(p.draft.id)
            await saveSentCopy(raw, account: p.account)
        } catch {
            // Ingenting går tapt: e-posten åpnes igjen så du kan prøve på nytt.
            if !showCompose {
                draft = p.draft
                draftStatus = "Ble ikke sendt: \(error.localizedDescription)"
                showCompose = true
            }
            errorMessage = "E-posten «\(p.message.subject)» ble ikke sendt: \(error.localizedDescription)"
        }
    }

    /// Sender alt som venter (brukes når appen avsluttes).
    func flushPendingSends() async {
        for p in pendingSends { await deliver(p.id) }
    }

    // MARK: - Planlagt sending

    /// Legger e-posten i «Utkast» og sender den på valgt tidspunkt.
    func scheduleSend(_ d: OutgoingDraft, at date: Date) async throws {
        guard let a = sendingAccount(for: d) else { throw MailError.invalidInput("Ingen konto.") }
        var msg = try outgoing(from: d)
        AddressBook.shared.learnSent(header: d.to + ", " + d.cc)
        msg.messageID = SMTPClient.newMessageID(for: a)
        let client = try await IMAPClient.connect(account: a, password: try Keychain.password(for: a.email))
        guard let folder = await draftsFolder(for: a, client: client) else {
            await client.logout()
            throw MailError.server("Fant ingen utkastmappe på serveren. Planlagt sending trenger den.")
        }
        do {
            let uid = try await client.append(folder, message: Data(SMTPClient.build(msg, account: a).utf8), flags: "\\Seen \\Draft")
            await client.logout()
            scheduled.append(ScheduledSend(accountEmail: a.email, sendAt: date, to: msg.to + msg.cc,
                                           subject: msg.subject, messageID: msg.messageID ?? "", folder: folder, uid: uid))
            ScheduledSend.save(scheduled)
        } catch {
            await client.logout()
            throw error
        }
        // Utkastet som ble lagret automatisk underveis trengs ikke lenger.
        await deleteServerDraft(d.id)
        showCompose = false
        draft = OutgoingDraft()
        showToast("Sendes \(LaterTimes.describe(date))")
    }

    /// Avbryter planlagt sending. E-posten blir liggende i «Utkast».
    func cancelScheduled(_ id: UUID) {
        scheduled.removeAll { $0.id == id }
        ScheduledSend.save(scheduled)
        showToast("Planlagt sending avbrutt – e-posten ligger i Utkast")
    }

    func sendScheduledNow(_ id: UUID) async {
        guard let i = scheduled.firstIndex(where: { $0.id == id }) else { return }
        scheduled[i].sendAt = Date()
        scheduled[i].retryAfter = nil
        await processDue()
    }

    private func sendScheduled(_ s: ScheduledSend) async throws -> Bool {
        guard let a = account(email: s.accountEmail) else { return false }
        let client = try await IMAPClient.connect(account: a, password: try Keychain.password(for: a.email))
        do {
            var uids = try await client.uids(messageID: s.messageID, in: s.folder)
            if uids.isEmpty, let uid = s.uid { uids = [uid] }
            guard let uid = uids.first else {
                await client.logout()
                return false
            }
            let raw = try await client.fetchRaw(uid: uid, mailbox: s.folder)
            let text = SMTPClient.refreshDateHeader(String(decoding: raw, as: UTF8.self))
            try await SMTPClient.sendRaw(text, recipients: s.to, account: a, password: try Keychain.password(for: a.email))
            try? await client.expunge(uids: [uid], in: s.folder)
            await client.logout()
            await saveSentCopy(text, account: a)
            return true
        } catch {
            await client.logout()
            throw error
        }
    }

    // MARK: - Utsette e-post

    /// Flytter e-postene til «Utsatt» og tilbake til innboksen på valgt tidspunkt.
    func snooze(uids: [UInt32], until date: Date) async {
        let targets = uids.compactMap { message($0) }
        let missing = targets.filter { $0.messageID.isEmpty }
        if !missing.isEmpty {
            errorMessage = "\(missing.count) av e-postene mangler Message-ID og kan ikke utsettes."
        }
        let ok = targets.filter { !$0.messageID.isEmpty }
        guard !ok.isEmpty else { return }
        // Lag mappen «Utsatt» i kontoene som trenger den.
        var snoozeFolder: [String: MailFolder] = [:]
        for g in grouped(ok.map(\.uid)) where snoozeFolder[g.account.email] == nil {
            let list = g.account.email == account?.email ? folders : (folderCache[g.account.email] ?? [])
            if let f = list.first(where: { $0.path.caseInsensitiveCompare(Snooze.folderName) == .orderedSame }) {
                snoozeFolder[g.account.email] = f
                continue
            }
            let f = MailFolder(path: Snooze.folderName, kind: .other)
            _ = await withClient(g.account) { client in
                _ = try? await client.createFolder(f.path)
            }
            snoozeFolder[g.account.email] = f
            if g.account.email == account?.email { folders.append(f) }
            folderCache[g.account.email, default: []].append(f)
        }
        // Hvor e-postene ligger nå, så de kan flyttes tilbake dit.
        var records: [Snooze] = []
        for m in ok {
            guard let loc = location(of: m.uid) else { continue }
            let from = loc.1.caseInsensitiveCompare(Snooze.folderName) == .orderedSame ? "INBOX" : loc.1
            records.append(Snooze(accountEmail: loc.0.email, messageID: m.messageID, until: date,
                                  subject: m.subject, from: MIME.displayName(from: m.from), returnTo: from))
        }
        let moved = await move(uids: ok.map(\.uid), missing: "Fant ikke mappen «Utsatt».") { snoozeFolder[$0.email] }
        guard moved else { return }
        let ids = Set(records.map(\.messageID))
        snoozes.removeAll { ids.contains($0.messageID) }
        snoozes += records
        Snooze.save(snoozes)
        showToast("Utsatt til \(LaterTimes.describe(date))")
    }

    /// Når kommer denne e-posten tilbake? (vises i lista i «Utsatt»)
    func snoozedUntil(_ m: MessageSummary) -> Date? {
        guard !m.messageID.isEmpty else { return nil }
        return snoozes.first { $0.messageID == m.messageID }?.until
    }

    /// Flytt tilbake til innboksen nå.
    func unsnoozeNow(uids: [UInt32]) async {
        let ids = Set(uids.compactMap { message($0)?.messageID }.filter { !$0.isEmpty })
        for i in snoozes.indices where ids.contains(snoozes[i].messageID) {
            snoozes[i].until = Date()
            snoozes[i].retryAfter = nil
        }
        await processDue()
    }

    private func returnSnoozed(_ s: Snooze) async throws {
        guard let a = account(email: s.accountEmail) else { return }
        let client = try await IMAPClient.connect(account: a, password: try Keychain.password(for: a.email))
        do {
            let uids = try await client.uids(messageID: s.messageID, in: Snooze.folderName)
            if !uids.isEmpty {
                try await client.move(uids: uids, from: Snooze.folderName, to: s.returnTo)
                // Vis den som ulest igjen, så den blir lagt merke til.
                let back = try await client.uids(messageID: s.messageID, in: s.returnTo)
                try? await client.setFlag("\\Seen", on: false, uids: back, in: s.returnTo)
                Notifier.post(title: "Tilbake: \(s.subject)", body: "Fra \(s.from) – utsatt e-post er tilbake i innboksen.",
                              accountEmail: a.email, uid: back.max(), folder: s.returnTo)
            }
            await client.logout()
        } catch {
            await client.logout()
            throw error
        }
    }

    // MARK: - Tidsstyrt arbeid

    /// Sender planlagte e-poster og henter tilbake utsatte når tiden er inne.
    /// Var appen lukket på tidspunktet, skjer det straks den åpnes igjen.
    func processDue() async {
        let now = Date()
        var changed = false
        for s in scheduled where s.sendAt <= now && (s.retryAfter ?? .distantPast) <= now {
            do {
                let sent = try await sendScheduled(s)
                scheduled.removeAll { $0.id == s.id }
                if sent {
                    Notifier.post(title: "Planlagt e-post sendt", body: s.subject.isEmpty ? "(uten emne)" : s.subject,
                                  accountEmail: s.accountEmail, uid: nil, folder: nil)
                    showToast("Planlagt e-post sendt: \(s.subject)")
                } else {
                    errorMessage = "Fant ikke den planlagte e-posten «\(s.subject)» i Utkast, så den ble ikke sendt. Ble den sendt eller slettet et annet sted?"
                }
            } catch {
                if let i = scheduled.firstIndex(where: { $0.id == s.id }) {
                    scheduled[i].lastError = error.localizedDescription
                    scheduled[i].retryAfter = now.addingTimeInterval(120)
                }
            }
            changed = true
        }
        if changed { ScheduledSend.save(scheduled) }

        var snoozeChanged = false
        var touched = Set<String>()
        for s in snoozes where s.until <= now && (s.retryAfter ?? .distantPast) <= now {
            do {
                try await returnSnoozed(s)
                snoozes.removeAll { $0.id == s.id }
                touched.insert(s.accountEmail)
            } catch {
                if let i = snoozes.firstIndex(where: { $0.id == s.id }) {
                    snoozes[i].retryAfter = now.addingTimeInterval(120)
                }
            }
            snoozeChanged = true
        }
        if snoozeChanged { Snooze.save(snoozes) }
        if !touched.isEmpty && (unified || touched.contains(account?.email ?? "")) && !isLoading {
            await refresh()
        }
    }
}
