import SwiftUI

// Regler: «flytt alt fra X til mappe Y». Gjelder ny e-post i innboksen så snart den kommer
// (mens MailPulse er åpen), og kan kjøres på det som allerede ligger i innboksen.

struct MailRule: Codable, Identifiable, Equatable {
    enum Field: String, Codable, CaseIterable, Identifiable {
        case from, to, subject
        var id: String { rawValue }
        var title: String {
            switch self {
            case .from: return "Avsender"
            case .to: return "Mottaker"
            case .subject: return "Emne"
            }
        }
    }

    enum Match: String, Codable, CaseIterable, Identifiable {
        case contains, equals, domain
        var id: String { rawValue }
        var title: String {
            switch self {
            case .contains: return "inneholder"
            case .equals: return "er nøyaktig"
            case .domain: return "er fra domenet"
            }
        }
    }

    var id = UUID()
    var name = ""
    var enabled = true
    /// Kontoen regelen gjelder (mappene er forskjellige fra konto til konto).
    var account: String
    var field: Field = .from
    var match: Match = .contains
    var value = ""
    /// Mappen e-posten flyttes til (sti på serveren). Tom = ikke flytt.
    var targetFolder = ""
    var markRead = false
    var flag = false

    var isUsable: Bool {
        !value.trimmingCharacters(in: .whitespaces).isEmpty && (!targetFolder.isEmpty || markRead || flag)
    }

    func matches(_ m: MessageSummary) -> Bool {
        let v = value.trimmingCharacters(in: .whitespaces).lowercased()
        guard !v.isEmpty else { return false }
        let haystack: String
        switch field {
        case .from: haystack = m.from
        case .to: haystack = m.to
        case .subject: haystack = m.subject
        }
        let h = haystack.lowercased()
        switch match {
        case .contains:
            return h.contains(v)
        case .equals:
            if field == .subject { return h.trimmingCharacters(in: .whitespaces) == v }
            return MIME.addressList(haystack).contains { $0.email == v } || h == v
        case .domain:
            let d = v.hasPrefix("@") ? String(v.dropFirst()) : v
            return MIME.addressList(haystack).contains { $0.email.hasSuffix("@" + d) || $0.email.hasSuffix("." + d) }
        }
    }

    /// «Avsender inneholder "nyhetsbrev" → flytt til Nyheter, merk lest».
    func summary(folderName: (String) -> String) -> String {
        var actions: [String] = []
        if !targetFolder.isEmpty { actions.append("flytt til «\(folderName(targetFolder))»") }
        if markRead { actions.append("merk som lest") }
        if flag { actions.append("stjerne") }
        return "\(field.title) \(match.title) «\(value)» → " + (actions.isEmpty ? "ingenting" : actions.joined(separator: ", "))
    }

    private static let key = "mailRules.v1"

    static func load() -> [MailRule] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([MailRule].self, from: data)) ?? []
    }

    static func save(_ list: [MailRule]) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
    }
}

@MainActor
final class RuleStore: ObservableObject {
    static let shared = RuleStore()
    @Published var rules: [MailRule] = MailRule.load() {
        didSet { MailRule.save(rules) }
    }

    func rules(for email: String) -> [MailRule] {
        rules.filter { $0.enabled && $0.isUsable && $0.account.lowercased() == email.lowercased() }
    }
}

/// Resultatet av å kjøre reglene på noen e-poster.
struct RuleOutcome {
    /// E-poster som ble flyttet ut av innboksen.
    var moved: Set<UInt32> = []
    /// E-poster som ble merket som lest.
    var markedRead: Set<UInt32> = []
    /// Regelnavn → antall e-poster.
    var counts: [String: Int] = [:]
    var total: Int { counts.values.reduce(0, +) }
}

enum RuleRunner {
    /// Kjører reglene på e-poster i innboksen. Første regel som passer, bestemmer.
    @MainActor
    static func apply(_ rules: [MailRule], to list: [MessageSummary], inbox: String, client: IMAPClient,
                      folderName: (String) -> String) async -> RuleOutcome {
        var outcome = RuleOutcome()
        guard !rules.isEmpty, !list.isEmpty else { return outcome }
        var byRule: [UUID: [UInt32]] = [:]
        for m in list {
            if let r = rules.first(where: { $0.matches(m) }) { byRule[r.id, default: []].append(m.uid) }
        }
        for r in rules {
            guard let uids = byRule[r.id], !uids.isEmpty else { continue }
            do {
                if r.markRead {
                    try await client.setFlag("\\Seen", on: true, uids: uids, in: inbox)
                    outcome.markedRead.formUnion(uids)
                }
                if r.flag { try await client.setFlag("\\Flagged", on: true, uids: uids, in: inbox) }
                if !r.targetFolder.isEmpty && r.targetFolder != inbox {
                    try await client.move(uids: uids, from: inbox, to: r.targetFolder)
                    outcome.moved.formUnion(uids)
                }
                let label = r.name.isEmpty ? r.summary(folderName: folderName) : r.name
                outcome.counts[label, default: 0] += uids.count
            } catch {
                continue   // f.eks. mappen finnes ikke lenger; de andre reglene kjøres likevel
            }
        }
        return outcome
    }
}

extension MailStore {
    /// Mappenavnet slik det vises, for en sti i en konto.
    func folderDisplayName(_ path: String, account email: String) -> String {
        let list = email == account?.email ? folders : (folderCache[email] ?? [])
        return list.first { $0.path == path }?.displayName ?? MailFolder(path: path, kind: .other).displayName
    }

    /// Kjører reglene på de siste e-postene i innboksen (knappen «Kjør nå»).
    func runRulesNow(for a: Account, lastCount: Int = 500) async -> Int {
        let rules = RuleStore.shared.rules(for: a.email)
        guard !rules.isEmpty else { return 0 }
        var total = 0
        await withClient(a) { client in
            let inbox = (try? await client.listFolders())?.first { $0.kind == .inbox }?.path ?? "INBOX"
            let list = try await client.fetchRecent(mailbox: inbox, count: lastCount)
            let outcome = await RuleRunner.apply(rules, to: list, inbox: inbox, client: client) {
                self.folderDisplayName($0, account: a.email)
            }
            total = outcome.total
        }
        Insights.bump(.rules, by: total)
        if total > 0, isShowingInbox(of: a) || account?.email == a.email { await refresh() }
        return total
    }

    /// Ny e-post har gått gjennom reglene: si fra hva som skjedde.
    func rulesWereApplied(_ outcome: RuleOutcome, in a: Account) {
        guard outcome.total > 0 else { return }
        Insights.bump(.rules, by: outcome.total)
        let text: String
        if outcome.counts.count == 1, let first = outcome.counts.first {
            let name = first.key, n = first.value
            text = n == 1 ? "Regel «\(name)» ble brukt på 1 ny e-post." : "Regel «\(name)» ble brukt på \(n) nye e-poster."
        } else {
            text = "Reglene dine ble brukt på \(outcome.total) nye e-poster."
        }
        showToast(text)
        if isShowingInbox(of: a) && !isLoading { Task { await refresh() } }
    }

    /// Ny regel ut fra e-posten («Lag regel for avsenderen …»).
    func newRule(from m: MessageSummary) -> MailRule {
        let email = m.accountEmail.isEmpty ? (account?.email ?? "") : m.accountEmail
        let sender = MIME.address(from: m.from).lowercased()
        return MailRule(name: "", account: email, field: .from, match: .equals, value: sender)
    }
}

// MARK: - Innstillinger → Regler

struct RulesSettings: View {
    @EnvironmentObject var store: MailStore
    @ObservedObject private var ruleStore = RuleStore.shared
    @State private var editing: MailRule?
    @State private var status: String?
    @State private var running = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Reglene gjelder ny e-post i innboksen mens MailPulse er åpen. Den første regelen som passer, bestemmer.")
                .font(.caption).foregroundColor(Theme.neutralText).fixedSize(horizontal: false, vertical: true)
            List {
                ForEach($ruleStore.rules) { $rule in
                    HStack(spacing: 8) {
                        Toggle("", isOn: $rule.enabled).labelsHidden()
                        VStack(alignment: .leading, spacing: 1) {
                            Text(rule.name.isEmpty ? "Regel" : rule.name).font(.system(size: 12.5, weight: .medium))
                            Text(rule.summary { store.folderDisplayName($0, account: rule.account) })
                                .font(.system(size: 11)).foregroundColor(Theme.neutralText).lineLimit(2)
                            if store.accounts.count > 1 {
                                Text(rule.account).font(.system(size: 10.5)).foregroundColor(Theme.muted)
                            }
                        }
                        Spacer()
                        Button("Endre") { editing = rule }.buttonStyle(.borderless)
                        Button { ruleStore.rules.removeAll { $0.id == rule.id } } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Slett regelen")
                    }
                }
                .onMove { ruleStore.rules.move(fromOffsets: $0, toOffset: $1) }
            }
            .frame(height: 230)
            HStack {
                Button("Ny regel …") {
                    editing = MailRule(account: store.account?.email ?? store.accounts.first?.email ?? "")
                }
                Button("Kjør reglene på innboksen nå") { runNow() }
                    .disabled(ruleStore.rules.isEmpty || running)
                if running { ProgressView().controlSize(.small) }
                Spacer()
            }
            if let status { Text(status).font(.caption).foregroundColor(Theme.neutralText) }
        }
        .padding(16)
        .sheet(item: $editing) { rule in
            RuleEditor(rule: rule) { saved in
                if let i = ruleStore.rules.firstIndex(where: { $0.id == saved.id }) {
                    ruleStore.rules[i] = saved
                } else {
                    ruleStore.rules.append(saved)
                }
                editing = nil
            } onCancel: { editing = nil }
            .environmentObject(store)
        }
    }

    private func runNow() {
        running = true
        status = nil
        Task {
            var total = 0
            for a in store.accounts { total += await store.runRulesNow(for: a) }
            status = total == 0 ? "Ingen e-poster i innboksen passet med reglene." : "Reglene ble brukt på \(total) e-poster."
            running = false
        }
    }
}

struct RuleEditor: View {
    @EnvironmentObject var store: MailStore
    @State var rule: MailRule
    let onSave: (MailRule) -> Void
    let onCancel: () -> Void
    @State private var folderList: [MailFolder] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Regel").font(.headline)
            Form {
                TextField("Navn (valgfritt)", text: $rule.name)
                if store.accounts.count > 1 {
                    Picker("Konto", selection: $rule.account) {
                        ForEach(store.accounts, id: \.email) { Text($0.email).tag($0.email) }
                    }
                    .onChange(of: rule.account) { _ in rule.targetFolder = ""; loadFolders() }
                }
                Picker("Når", selection: $rule.field) {
                    ForEach(MailRule.Field.allCases) { Text($0.title).tag($0) }
                }
                Picker("", selection: $rule.match) {
                    ForEach(MailRule.Match.allCases) { Text($0.title).tag($0) }
                }
                if rule.field == .from || rule.field == .to {
                    RecipientField(text: $rule.value, placeholder: rule.match == .domain ? "eksempel.no" : "navn@eksempel.no",
                                   single: true, bordered: true)
                } else {
                    TextField("Tekst", text: $rule.value)
                }
                Picker("Flytt til", selection: $rule.targetFolder) {
                    Text("Ikke flytt").tag("")
                    ForEach(folderList.filter { $0.kind != .inbox && $0.kind != .drafts && $0.kind != .sent }) { f in
                        Text(f.displayName).tag(f.path)
                    }
                }
                Toggle("Merk som lest", isOn: $rule.markRead)
                Toggle("Gi stjerne", isOn: $rule.flag)
            }
            HStack {
                Spacer()
                Button("Avbryt", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Lagre") { onSave(rule) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!rule.isUsable)
            }
        }
        .padding(18)
        .frame(width: 420)
        .onAppear(perform: loadFolders)
    }

    private func loadFolders() {
        folderList = rule.account == store.account?.email ? store.folders : (store.folderCache[rule.account] ?? [])
    }
}
