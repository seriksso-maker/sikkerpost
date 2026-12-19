import SwiftUI

// Prioritering av innboksen (P1/P2/P3), smarte visninger (Viktig, Venter på meg, Oppfølging)
// og rekkefølge i lista. Alt regnes ut på Mac-en fra avsender, emne, forhåndsvisning og flagg.
// Ingenting sendes noe sted.

enum Priority: Int, CaseIterable, Identifiable, Codable, Comparable {
    case high = 1, medium = 2, low = 3
    var id: Int { rawValue }

    static func < (a: Priority, b: Priority) -> Bool { a.rawValue < b.rawValue }

    var code: String { "P\(rawValue)" }

    var title: String {
        switch self {
        case .high: return "Høy"
        case .medium: return "Middels"
        case .low: return "Lav"
        }
    }

    var groupTitle: String {
        switch self {
        case .high: return "Høy prioritet"
        case .medium: return "Middels prioritet"
        case .low: return "Lav prioritet"
        }
    }

    var color: Color {
        switch self {
        case .high: return Theme.dynamic(light: 0xDC2626, dark: 0xF87171)
        case .medium: return Theme.dynamic(light: 0xD97706, dark: 0xFBBF24)
        case .low: return Theme.dynamic(light: 0x0F8A5F, dark: 0x4ADE9F)
        }
    }
}

/// Rekkefølgen i lista (filterchipsene «Nyeste» og «Prioritet»).
enum ListSort: String {
    case newest, priority
    static let key = "listSort.v1"
}

/// Visningene under «Visninger» i sidepanelet.
enum SmartView: String, CaseIterable, Identifiable {
    case important, waiting, followUp
    var id: String { rawValue }

    var title: String {
        switch self {
        case .important: return "Viktig"
        case .waiting: return "Venter på meg"
        case .followUp: return "Oppfølginger"
        }
    }

    var icon: String {
        switch self {
        case .important: return "exclamationmark.circle"
        case .waiting: return "hourglass"
        case .followUp: return "bell"
        }
    }

    var help: String {
        switch self {
        case .important: return "E-post med høy eller middels prioritet (P1 og P2)"
        case .waiting: return "E-post fra folk som venter på svar fra deg"
        case .followUp: return "E-post med stjerne eller påminnelse. Lag en påminnelse ved å høyreklikke en e-post eller under «Foreslåtte handlinger»."
        }
    }
}

enum Triage {
    static let badgesKey = "triage.badges.v1"

    static let urgentWords = ["haster", "hastesak", "viktig", "urgent", "asap", "snarest", "straks", "frist", "deadline",
                              "umiddelbart", "purring", "inkasso", "siste frist", "betalingspåminnelse", "action required",
                              "handling kreves", "innen i dag", "innen fredag", "innen mandag", "i dag", "i morgen",
                              "kritisk", "critical", "important", "overdue", "forfalt"]
    static let requestWords = ["kan du", "kunne du", "vil du", "trenger", "send meg", "gi beskjed", "svar", "bekreft",
                               "hva tenker du", "passer det", "could you", "can you", "please", "let me know",
                               "would you", "are you", "do you", "when can"]

    /// Prioritet ut fra kategori og innhold (uten manuelle valg).
    static func automatic(_ m: MessageSummary, category: MailCategory, suspicious: Bool) -> Priority {
        if suspicious { return .low }
        if m.flagged { return .high }
        let text = (m.subject + " " + m.preview).lowercased()
        let urgent = urgentWords.contains { text.contains($0) }
        switch category {
        case .important:
            return urgent ? .high : .medium
        case .bill:
            return ["purring", "inkasso", "forfalt", "overdue", "siste frist"].contains { text.contains($0) } ? .high : .medium
        case .travel:
            return .medium
        case .other:
            let personalish = !m.isBulk && !AddressBook.isNoReply(MIME.address(from: m.from).lowercased())
            return personalish && (urgent || asksForReply(m)) ? .medium : .low
        default:
            return .low
        }
    }

    /// Ser det ut som avsenderen venter på et svar?
    static func asksForReply(_ m: MessageSummary) -> Bool {
        let text = (m.subject + " " + m.preview).lowercased()
        return text.contains("?") || requestWords.contains { text.contains($0) }
    }

    // MARK: Manuell prioritet

    private static let overridesKey = "priority.overrides.v1"
    private static var overrideCache: [String: Priority]?

    static var overrides: [String: Priority] {
        if let c = overrideCache { return c }
        let map = UserDefaults.standard.data(forKey: overridesKey)
            .flatMap { try? JSONDecoder().decode([String: Priority].self, from: $0) } ?? [:]
        overrideCache = map
        return map
    }

    static func key(for m: MessageSummary) -> String {
        m.messageID.isEmpty ? "\(m.accountEmail)|\(m.folderPath)|\(m.realUID)" : m.messageID
    }

    static func setOverride(_ p: Priority?, for keys: [String]) {
        var map = overrides
        for k in keys { map[k] = p }
        // Hold lista kort: de nyeste 2000 holder lenge.
        if map.count > 2000 { map = Dictionary(uniqueKeysWithValues: map.map { ($0.key, $0.value) }.suffix(2000)) }
        if let data = try? JSONEncoder().encode(map) { UserDefaults.standard.set(data, forKey: overridesKey) }
        overrideCache = map
    }
}

extension MailStore {
    func priority(of m: MessageSummary) -> Priority {
        let same = message(m.uid)?.from == m.from
        if same, let p = priorityCache[m.uid] { return p }
        let p = Triage.overrides[Triage.key(for: m)]
            ?? Triage.automatic(m, category: category(of: m), suspicious: assessment(for: m).level == .suspicious)
        if same { priorityCache[m.uid] = p }
        return p
    }

    func setPriority(_ p: Priority?, for uids: [UInt32]) {
        let keys = uids.compactMap { message($0) }.map(Triage.key(for:))
        Triage.setOverride(p, for: keys)
        invalidateListCaches()
        objectWillChange.send()
    }

    /// Mine egne adresser (alle kontoene).
    var myAddresses: Set<String> { Set(accounts.map { $0.email.lowercased() }) }

    /// Venter avsenderen på svar fra meg? Ser på den nyeste e-posten i samtalen.
    func isWaitingOnMe(_ m: MessageSummary, members: [MessageSummary]) -> Bool {
        let all = members.isEmpty ? [m] : members
        if all.contains(where: { $0.answered }) { return false }
        let latest = all.max { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) } ?? m
        let from = MIME.address(from: latest.from).lowercased()
        if myAddresses.contains(from) || latest.isBulk || AddressBook.isNoReply(from) { return false }
        if let d = latest.date, d < Date().addingTimeInterval(-21 * 86_400) { return false }
        let cat = category(of: latest)
        guard cat == .important || cat == .other || cat == .bill else { return false }
        return cat == .important ? true : Triage.asksForReply(latest)
    }

    /// Gjelder smarte visninger her? (Bare i innboksen eller «Alle innbokser», ikke under søk.)
    var smartViewActive: Bool {
        smartView != nil && aiFilter == nil && (unified || selectedFolder.kind == .inbox)
    }

    func matchesSmartView(_ sv: SmartView, _ m: MessageSummary, members: [MessageSummary]) -> Bool {
        let all = members.isEmpty ? [m] : members
        switch sv {
        case .important:
            return all.contains { priority(of: $0) <= .medium }
        case .waiting:
            return isWaitingOnMe(m, members: all)
        case .followUp:
            return all.contains { $0.flagged || FollowUpStore.shared.has(messageID: $0.messageID) }
        }
    }

    /// Antall samtaler (eller e-poster) i hver smart visning. Bare når innboksen vises.
    var smartViewCounts: [SmartView: Int] {
        memoized("smartViewCounts") { computeSmartViewCounts() }
    }

    private func computeSmartViewCounts() -> [SmartView: Int] {
        guard aiFilter == nil, unified || selectedFolder.kind == .inbox else { return [:] }
        var out: [SmartView: Int] = [:]
        for m in messages where rowUID(for: m.uid) == m.uid {
            let members = threadMembers(of: m.uid).compactMap { message($0) }
            for sv in SmartView.allCases where matchesSmartView(sv, m, members: members) {
                if sv == .important && !members.contains(where: { !$0.seen }) { continue }   // bare uleste teller
                out[sv, default: 0] += 1
            }
        }
        return out
    }

    /// Åpner en smart visning i innboksen (eller i «Alle innbokser» hvis den vises).
    func showSmartView(_ sv: SmartView) async {
        if !unified && selectedFolder.kind != .inbox, let inbox = folder(.inbox) {
            await select(folder: inbox)
        }
        unreadOnly = false
        categoryFilter = nil
        smartView = sv
        selectedUID = nil
        currentMessage = nil
    }

    /// Mappen «Utsatt» i kontoen som vises.
    var snoozeFolder: MailFolder? {
        folders.first { $0.path == Snooze.folderName || $0.displayName == Snooze.folderName }
    }

    /// Sorterer lista etter valgt rekkefølge (stabilt: innen samme prioritet er nyeste først).
    func sortedForList(_ list: [MessageSummary]) -> [MessageSummary] {
        guard listSort == .priority else { return list }
        return list.enumerated().sorted { a, b in
            let pa = priority(of: a.element), pb = priority(of: b.element)
            return pa != pb ? pa < pb : a.offset < b.offset
        }.map(\.element)
    }

    /// Grupper i lista: etter dato, eller etter prioritet når lista er sortert slik.
    func listGroups(_ list: [MessageSummary]) -> [DateGroup] {
        guard listSort == .priority else { return DateGroup.group(list) }
        var buckets: [Priority: [MessageSummary]] = [:]
        for m in list { buckets[priority(of: m), default: []].append(m) }
        return Priority.allCases.compactMap { p in
            buckets[p].map { DateGroup(title: p.groupTitle, messages: $0) }
        }
    }
}

// MARK: - Visning

/// «P1 Høy»-merket i lista og over en åpen e-post.
struct PriorityBadge: View {
    let priority: Priority
    var compact = false

    var body: some View {
        HStack(spacing: 3) {
            Text(priority.code).fontWeight(.bold)
            if !compact { Text(priority.title) }
        }
        .font(.system(size: compact ? 9.5 : 10.5))
        .foregroundColor(priority.color)
        .padding(.horizontal, compact ? 4 : 6).padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 4).fill(priority.color.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(priority.color.opacity(0.55), lineWidth: 1))
        .fixedSize()
        .help("\(priority.groupTitle). Høyreklikk e-posten for å endre.")
    }
}

/// Filterchips over lista: Alle · Uleste | Nyeste · Prioritet.
struct ListFilterChips: View {
    @EnvironmentObject var store: MailStore

    var body: some View {
        HStack(spacing: 6) {
            chip("Alle", on: !store.unreadOnly) { store.unreadOnly = false }
            chip("Uleste", on: store.unreadOnly) { store.unreadOnly = true }
            Rectangle().fill(Theme.line).frame(width: 1, height: 16).padding(.horizontal, 2)
            chip("Nyeste", icon: "arrow.down", on: store.listSort == .newest) { store.listSort = .newest }
            chip("Prioritet", icon: "flag", on: store.listSort == .priority) { store.listSort = .priority }
            Spacer(minLength: 0)
            if let sv = store.smartView, store.smartViewActive {
                Button { store.smartView = nil } label: {
                    HStack(spacing: 3) {
                        Image(systemName: sv.icon)
                        Text(sv.title)
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                    }
                    .font(.system(size: 11))
                    .foregroundColor(Theme.accentText)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.accentSoft))
                }
                .buttonStyle(.plain)
                .help("Tilbake til hele innboksen")
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 8)
    }

    private func chip(_ title: String, icon: String? = nil, on: Bool, action: @escaping () -> Void) -> some View {
        // «SentIQ»: valgt filter er helt grønt med hvit tekst, de andre hvite piller med kant.
        let solid = AppDesign.current.navySidebar
        return Button(action: action) {
            HStack(spacing: 3) {
                if let icon { Image(systemName: icon).font(.system(size: 9.5, weight: .semibold)) }
                Text(title).font(.system(size: 11.5, weight: on ? .semibold : .regular))
            }
            .foregroundColor(on ? (solid ? .white : Theme.accentText) : (solid ? .primary : Theme.neutralText))
            .padding(.horizontal, solid ? 12 : 10).padding(.vertical, solid ? 5 : 3)
            .background(Capsule().fill(on ? (solid ? Theme.accent : Theme.accentSoft) : (solid ? Theme.card : Color.clear)))
            .overlay(Capsule().stroke(on ? Theme.accent : Theme.line, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// «Prioritet»-undermeny ved høyreklikk.
struct PriorityMenuItems: View {
    @EnvironmentObject var store: MailStore
    let uids: [UInt32]

    var body: some View {
        Menu("Prioritet") {
            ForEach(Priority.allCases) { p in
                Button("\(p.code) \(p.title)") { store.setPriority(p, for: uids) }
            }
            Divider()
            Button("Automatisk") { store.setPriority(nil, for: uids) }
        }
    }
}

// MARK: - Statistikk til oversikten

/// Tellere for det appen har gjort for deg (per dag, de siste 30 dagene). Lagres i UserDefaults.
enum Insights {
    enum Kind: String, CaseIterable { case spam, rules, aiDrafts, reminders }

    private static let key = "insights.v1"

    private static func dayKey(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func load() -> [String: [String: Int]] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Int]]) ?? [:]
    }

    static func bump(_ kind: Kind, by n: Int = 1) {
        guard n > 0 else { return }
        var all = load()
        let today = dayKey(Date())
        all[today, default: [:]][kind.rawValue, default: 0] += n
        let cutoff = dayKey(Date().addingTimeInterval(-30 * 86_400))
        all = all.filter { $0.key >= cutoff }
        UserDefaults.standard.set(all, forKey: key)
    }

    /// Sum de siste `days` dagene.
    static func total(_ kind: Kind, days: Int = 7) -> Int {
        let cutoff = dayKey(Date().addingTimeInterval(-Double(days - 1) * 86_400))
        return load().filter { $0.key >= cutoff }.values.reduce(0) { $0 + ($1[kind.rawValue] ?? 0) }
    }

    /// Antall per dag de siste `days` dagene, eldste først.
    static func perDay(_ kind: Kind, days: Int = 7) -> [(day: Date, count: Int)] {
        let all = load()
        let today = Calendar.current.startOfDay(for: Date())
        return (0..<days).reversed().map { back in
            let d = Calendar.current.date(byAdding: .day, value: -back, to: today) ?? today
            return (d, all[dayKey(d)]?[kind.rawValue] ?? 0)
        }
    }

    /// Anslått tid spart i minutter (spam 10 s, regel 15 s, AI-utkast 2 min, påminnelse 30 s).
    static func minutesSaved(days: Int = 7) -> Int {
        let seconds = total(.spam, days: days) * 10 + total(.rules, days: days) * 15
            + total(.aiDrafts, days: days) * 120 + total(.reminders, days: days) * 30
        return Int((Double(seconds) / 60).rounded())
    }
}

// MARK: - AI-tillit

/// Hvor sikker sorteringen er (kategori og prioritet) for hver e-post.
enum ConfidenceLevel: CaseIterable {
    case high, medium, low

    var title: String {
        switch self {
        case .high: return "Høy"
        case .medium: return "Middels"
        case .low: return "Lav"
        }
    }

    var color: Color {
        switch self {
        case .high: return Theme.good
        case .medium: return Priority.medium.color
        case .low: return Priority.high.color
        }
    }

    static func from(_ score: Double) -> ConfidenceLevel {
        score >= 0.85 ? .high : (score >= 0.6 ? .medium : .low)
    }
}

extension MailStore {
    /// 0–1: hvor sterkt signal sorteringen bygger på. Ditt eget valg er sikrest; avsenderlister og
    /// nyhetsbrev-hodet er sterke; ord i emnet er middels; «Annet» er usikkert.
    func confidence(of m: MessageSummary) -> Double {
        let addr = MIME.address(from: m.from).lowercased()
        if Triage.overrides[Triage.key(for: m)] != nil || senderCategories[addr] != nil || m.flagged { return 0.98 }
        if assessment(for: m).level == .suspicious { return 0.9 }
        switch category(of: m) {
        case .social: return 0.95
        case .newsletter: return m.isBulk ? 0.92 : 0.7
        case .important: return 0.9
        case .travel: return Categorizer.travelSenders.contains { addr.contains($0) } ? 0.9 : 0.72
        case .receipt: return Categorizer.receiptSenders.contains { addr.contains($0) } ? 0.88 : 0.74
        case .bill: return 0.8
        case .notification: return AddressBook.isNoReply(addr) ? 0.82 : 0.65
        case .other, .spam: return 0.45
        }
    }

    /// Snitt og fordeling for e-postene som er lastet inn.
    var confidenceSummary: (average: Double, shares: [ConfidenceLevel: Int], total: Int) {
        memoized("confidenceSummary") { computeConfidenceSummary() }
    }

    private func computeConfidenceSummary() -> (average: Double, shares: [ConfidenceLevel: Int], total: Int) {
        var shares: [ConfidenceLevel: Int] = [:]
        var sum = 0.0
        for m in messages {
            let c = confidence(of: m)
            sum += c
            shares[ConfidenceLevel.from(c), default: 0] += 1
        }
        return (messages.isEmpty ? 0 : sum / Double(messages.count), shares, messages.count)
    }
}
