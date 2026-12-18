import SwiftUI
import UserNotifications

// Påminnelser om e-post («Lag påminnelse») og foreslåtte handlinger under en åpen e-post:
// legg i kalender (datoer funnet i teksten), påminnelse, betalingsfrist, utsett.
// Alt finnes på Mac-en: datoene leses med macOS sin NSDataDetector.

struct FollowUp: Codable, Identifiable, Equatable {
    var id = UUID()
    var accountEmail: String
    var folderPath: String
    var serverUID: UInt32
    var messageID: String
    var subject: String
    var from: String
    var due: Date
    var note: String = ""
}

@MainActor
final class FollowUpStore: ObservableObject {
    static let shared = FollowUpStore()
    private static let key = "followups.v1"

    @Published private(set) var items: [FollowUp] = []
    /// Økes ved hver endring (lista med e-post bruker den for å vite når den må regnes ut på nytt).
    private(set) var version = 0

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let list = try? JSONDecoder().decode([FollowUp].self, from: data) {
            items = list
        }
    }

    func has(messageID: String) -> Bool {
        !messageID.isEmpty && items.contains { $0.messageID == messageID }
    }

    func item(for messageID: String) -> FollowUp? {
        messageID.isEmpty ? nil : items.first { $0.messageID == messageID }
    }

    var upcoming: [FollowUp] { items.sorted { $0.due < $1.due } }

    func add(_ f: FollowUp) {
        items.removeAll { !f.messageID.isEmpty && $0.messageID == f.messageID }
        items.append(f)
        save()
        schedule(f)
        Insights.bump(.reminders)
    }

    func remove(_ f: FollowUp) {
        items.removeAll { $0.id == f.id }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["followup-\(f.id.uuidString)"])
        save()
    }

    private func save() {
        version &+= 1
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: Self.key) }
        MailStore.shared?.invalidateListCaches()
        MailStore.shared?.objectWillChange.send()
    }

    /// Varsel på tidspunktet, også om MailPulse er lukket (macOS viser det).
    private func schedule(_ f: FollowUp) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let content = UNMutableNotificationContent()
        content.title = "Påminnelse: \(f.subject.isEmpty ? "(uten emne)" : f.subject)"
        content.body = f.note.isEmpty ? "Fra \(MIME.displayName(from: f.from))" : f.note
        content.sound = .default
        content.userInfo = ["account": f.accountEmail, "uid": Int(f.serverUID), "folder": f.folderPath]
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: f.due)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "followup-\(f.id.uuidString)",
                                                                     content: content, trigger: trigger))
    }
}

extension MailStore {
    /// Lager en påminnelse for en åpen e-post.
    func remind(about m: MessageBody, at date: Date, note: String = "") {
        let summary = summary(matching: m)
        let loc = summary.flatMap { location(of: $0.uid) }
        FollowUpStore.shared.add(FollowUp(accountEmail: loc?.0.email ?? m.accountEmail,
                                          folderPath: loc?.1 ?? selectedFolder.path,
                                          serverUID: loc?.2 ?? 0,
                                          messageID: m.messageID, subject: m.subject, from: m.from,
                                          due: date, note: note))
        showToast("Påminnelse \(LaterTimes.describe(date))")
    }

    /// Lager påminnelser for e-poster i lista (høyreklikk).
    func remind(uids: [UInt32], at date: Date) {
        for uid in uids {
            guard let m = message(uid), let loc = location(of: uid) else { continue }
            FollowUpStore.shared.add(FollowUp(accountEmail: loc.0.email, folderPath: loc.1, serverUID: loc.2,
                                              messageID: m.messageID, subject: m.subject, from: m.from, due: date))
        }
        showToast(uids.count == 1 ? "Påminnelse \(LaterTimes.describe(date))" : "\(uids.count) påminnelser \(LaterTimes.describe(date))")
    }

    /// E-posten i lista som hører til en åpen e-post.
    func summary(matching m: MessageBody) -> MessageSummary? {
        if let uid = selectedUID, let s = message(uid), s.messageID == m.messageID || m.messageID.isEmpty { return s }
        guard !m.messageID.isEmpty else { return nil }
        return messages.first { $0.messageID == m.messageID }
    }
}

/// Valgene for en påminnelse.
enum ReminderTimes {
    static func choices(now: Date = Date()) -> [LaterTimes.Choice] {
        var list = LaterTimes.snoozeChoices(now: now)
        let in3 = Calendar.current.startOfDay(for: now).addingTimeInterval(3 * 86_400 + 3_600)
        list.insert(LaterTimes.Choice(id: "3days", title: "Om tre dager", date: LaterTimes.next(hour: 9, after: in3)),
                    at: min(2, list.count))
        return list
    }
}

/// «Påminnelse»-undermeny ved høyreklikk.
struct ReminderMenuItems: View {
    @EnvironmentObject var store: MailStore
    let uids: [UInt32]

    var body: some View {
        Menu("Lag påminnelse") {
            ForEach(ReminderTimes.choices(), id: \.id) { c in
                Button("\(c.title) (\(LaterTimes.describe(c.date)))") { store.remind(uids: uids, at: c.date) }
            }
        }
    }
}

// MARK: - Foreslåtte handlinger

struct SuggestedAction: Identifiable {
    enum Kind { case calendar(Date, allDay: Bool, end: Date?), reminder, billDue(Date, amount: String?), snooze }
    let id = UUID()
    let kind: Kind
}

enum ActionFinder {
    /// Datoer fram i tid som står i teksten (maks to).
    static func dates(in text: String, now: Date = Date()) -> [(Date, Bool, Date?)] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return [] }
        let sample = String(LocalSummarizer.clean(text).prefix(5000))
        var out: [(Date, Bool, Date?)] = []
        let limit = now.addingTimeInterval(365 * 86_400)
        detector.enumerateMatches(in: sample, range: NSRange(sample.startIndex..., in: sample)) { r, _, stop in
            guard let r, let d = r.date, d > now, d < limit else { return }
            if out.contains(where: { abs($0.0.timeIntervalSince(d)) < 60 }) { return }
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            let allDay = (c.hour ?? 0) == 12 && (c.minute ?? 0) == 0 && !Self.hasTime(in: sample, range: r.range)
            let end = r.duration > 0 ? d.addingTimeInterval(r.duration) : nil
            out.append((d, allDay, end))
            if out.count >= 2 { stop.pointee = true }
        }
        return out
    }

    /// NSDataDetector setter kl. 12 når teksten bare har en dato. Står det et klokkeslett i treffet?
    private static func hasTime(in text: String, range: NSRange) -> Bool {
        guard let r = Range(range, in: text) else { return false }
        return text[r].range(of: "\\d{1,2}[:.]\\d{2}|kl\\.?\\s*\\d|\\d\\s*(am|pm)", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Beløp i en regning («kr 1 234,50», «NOK 499», «1 234 kr»).
    static func amount(in text: String) -> String? {
        let patterns = ["(kr\\.?|NOK)\\s?\\d[\\d .]*(,\\d{2})?", "\\d[\\d .]*(,\\d{2})?\\s?(kr|NOK)\\b"]
        for p in patterns {
            if let r = text.range(of: p, options: [.regularExpression, .caseInsensitive]) {
                return String(text[r]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    static func actions(for m: MessageBody, category: MailCategory?) -> [SuggestedAction] {
        let text = m.plainText ?? HTMLText.strip(m.html ?? "")
        var out: [SuggestedAction] = []
        let found = m.calendar == nil ? dates(in: m.subject + "\n" + text) : []
        if category == .bill, let due = found.first {
            out.append(SuggestedAction(kind: .billDue(due.0, amount: amount(in: text))))
        } else {
            for d in found { out.append(SuggestedAction(kind: .calendar(d.0, allDay: d.1, end: d.2))) }
        }
        out.append(SuggestedAction(kind: .reminder))
        out.append(SuggestedAction(kind: .snooze))
        return out
    }

    /// Enkel kalenderhendelse (.ics) som åpnes i Kalender-appen.
    static func ics(title: String, start: Date, allDay: Bool, end: Date?, note: String) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ";", with: "\\;")
                .replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: "\n", with: "\\n")
        }
        let utc = DateFormatter()
        utc.locale = Locale(identifier: "en_US_POSIX")
        utc.timeZone = TimeZone(identifier: "UTC")
        utc.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyyMMdd"
        var lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//MailPulse//NO", "BEGIN:VEVENT",
                     "UID:\(UUID().uuidString)@mailpulse", "DTSTAMP:\(utc.string(from: Date()))"]
        if allDay {
            lines.append("DTSTART;VALUE=DATE:\(day.string(from: start))")
            lines.append("DTEND;VALUE=DATE:\(day.string(from: start.addingTimeInterval(86_400)))")
        } else {
            lines.append("DTSTART:\(utc.string(from: start))")
            lines.append("DTEND:\(utc.string(from: end ?? start.addingTimeInterval(3_600)))")
        }
        lines += ["SUMMARY:\(esc(title))", "DESCRIPTION:\(esc(note))", "END:VEVENT", "END:VCALENDAR"]
        return lines.joined(separator: "\r\n") + "\r\n"
    }
}

/// «Foreslåtte handlinger» under en åpen e-post.
struct SuggestedActionsBar: View {
    @EnvironmentObject var store: MailStore
    @ObservedObject private var followUps = FollowUpStore.shared
    let message: MessageBody
    var inWindow = false
    @State private var customReminder = false

    var body: some View {
        let actions = MessageAnalysis.actions(for: message, category: store.summary(matching: message).map { store.category(of: $0) })
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "wand.and.stars").font(.system(size: 11))
                Text("Foreslåtte handlinger").font(.system(size: 12, weight: .semibold))
            }
            .foregroundColor(Theme.accent)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(actions) { a in tile(a) }
                }
                .padding(1)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
        .sheet(isPresented: $customReminder) {
            LaterPickerSheet(title: "Påminn meg", actionTitle: "Lag påminnelse") { date in
                store.remind(about: message, at: date)
            }
        }
    }

    @ViewBuilder private func tile(_ a: SuggestedAction) -> some View {
        switch a.kind {
        case let .calendar(date, allDay, end):
            ActionTile(icon: "calendar.badge.plus", title: "Legg i kalender",
                       detail: allDay ? date.formatted(date: .abbreviated, time: .omitted)
                                      : date.formatted(date: .abbreviated, time: .shortened)) {
                addToCalendar(date, allDay: allDay, end: end)
            }
        case let .billDue(date, amount):
            ActionTile(icon: "creditcard", title: "Påminn om forfall",
                       detail: [amount, "forfall " + date.formatted(date: .abbreviated, time: .omitted)]
                        .compactMap { $0 }.joined(separator: " · ")) {
                let dayBefore = Calendar.current.startOfDay(for: date).addingTimeInterval(-86_400 + 9 * 3_600)
                store.remind(about: message, at: max(dayBefore, Date().addingTimeInterval(3_600)),
                             note: "Regning forfaller \(date.formatted(date: .abbreviated, time: .omitted))" + (amount.map { " (\($0))" } ?? ""))
            }
        case .reminder:
            if let f = followUps.item(for: message.messageID) {
                ActionTile(icon: "bell.slash", title: "Fjern påminnelse", detail: LaterTimes.describe(f.due)) {
                    followUps.remove(f)
                }
            } else {
                ActionTile(icon: "bell.badge", title: "Lag påminnelse", detail: "Følg opp senere") {
                    var items: [(String, () -> Void)] = []
                    for c in ReminderTimes.choices() {
                        let run: () -> Void = { store.remind(about: message, at: c.date) }
                        items.append(("\(c.title) (\(LaterTimes.describe(c.date)))", run))
                    }
                    let custom: () -> Void = { customReminder = true }
                    items.append(("Velg dag og tid …", custom))
                    PopUpMenu.show(items)
                }
            }
        case .snooze:
            if !inWindow && !store.actionUIDs.isEmpty {
                ActionTile(icon: "clock.arrow.circlepath", title: "Utsett", detail: "Kommer tilbake senere") {
                    let targets = store.actionUIDs
                    var items: [(String, () -> Void)] = []
                    for c in LaterTimes.snoozeChoices() {
                        let run: () -> Void = { _ = Task { await store.snooze(uids: targets, until: c.date) } }
                        items.append(("\(c.title) (\(LaterTimes.describe(c.date)))", run))
                    }
                    PopUpMenu.show(items)
                }
            }
        }
    }

    private func addToCalendar(_ date: Date, allDay: Bool, end: Date?) {
        let note = "Fra e-post: \(MIME.displayName(from: message.from)) – \(message.subject)"
        let ics = ActionFinder.ics(title: message.subject.isEmpty ? "Avtale" : message.subject,
                                   start: date, allDay: allDay, end: end, note: note)
        AttachmentOpener.open(Attachment(filename: "hendelse.ics", mimeType: "text/calendar", data: Data(ics.utf8)))
    }
}

private struct ActionTile: View {
    let icon: String
    let title: String
    let detail: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .foregroundColor(Theme.accent)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.accentSoft))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundColor(.primary)
                    Text(detail).font(.system(size: 10.5)).foregroundColor(Theme.neutralText).lineLimit(1)
                }
                Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundColor(Theme.neutralText)
                    .padding(.leading, 4)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Theme.hover : Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
