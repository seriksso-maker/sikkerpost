import SwiftUI

// Mer om spam: vises når du klikker på spammåleren i oversikten.
// Viser spam per dag, hvorfor e-post ble stoppet, hvem som sender mest spam,
// hva som er stoppet siden appen startet (med «Angre») og hvordan filteret står til.

/// Fanene i Innstillinger, så andre deler av appen kan åpne riktig fane.
enum SettingsTab {
    static let key = "settings.tab.v1"
    static let general = "general", accounts = "accounts", signature = "signature", sending = "sending",
               spam = "spam", rules = "rules", templates = "templates", addressBook = "addressBook",
               encryption = "encryption"

    @MainActor static func open(_ tab: String) {
        UserDefaults.standard.set(tab, forKey: key)
        openSettingsWindow()
    }
}

/// Opptelling av stoppet spam per dag: grunn og avsenderdomene. Bare tall og domenenavn lagres
/// (ikke emne eller avsenderadresse), og bare de siste 30 dagene.
enum SpamStats {
    private static let key = "spam.stats.v1"

    private static func dayKey(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func load() -> [String: [String: Int]] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Int]]) ?? [:]
    }

    static func record(_ entries: [SpamLogEntry]) {
        guard !entries.isEmpty else { return }
        var all = load()
        let today = dayKey(Date())
        for e in entries {
            all[today, default: [:]]["r." + e.kind.rawValue, default: 0] += 1
            let domain = domain(of: e.from)
            if !domain.isEmpty { all[today, default: [:]]["d." + domain, default: 0] += 1 }
        }
        let cutoff = dayKey(Date().addingTimeInterval(-30 * 86_400))
        UserDefaults.standard.set(all.filter { $0.key >= cutoff }, forKey: key)
    }

    static func domain(of from: String) -> String {
        let address = MIME.address(from: from).lowercased()
        guard let at = address.lastIndex(of: "@") else { return "" }
        return String(address[address.index(after: at)...])
    }

    private static func sums(days: Int) -> [String: Int] {
        let cutoff = dayKey(Date().addingTimeInterval(-Double(days - 1) * 86_400))
        var out: [String: Int] = [:]
        for (day, values) in load() where day >= cutoff {
            for (k, n) in values { out[k, default: 0] += n }
        }
        return out
    }

    /// Antall per grunn de siste `days` dagene, flest først.
    static func reasons(days: Int = 7) -> [(reason: SpamReason, count: Int)] {
        let s = sums(days: days)
        var list: [(reason: SpamReason, count: Int)] = []
        for r in SpamReason.allCases {
            let n = s["r." + r.rawValue] ?? 0
            if n > 0 { list.append((r, n)) }
        }
        list.sort { a, b in a.count > b.count }
        return list
    }

    /// Avsenderdomenene med mest spam de siste `days` dagene.
    static func topDomains(days: Int = 7, limit: Int = 5) -> [(domain: String, count: Int)] {
        var list: [(domain: String, count: Int)] = []
        for (key, n) in sums(days: days) where key.hasPrefix("d.") {
            list.append((String(key.dropFirst(2)), n))
        }
        list.sort { a, b in a.count != b.count ? a.count > b.count : a.domain < b.domain }
        return Array(list.prefix(limit))
    }
}

/// Spamdetaljene (popover fra spammåleren).
struct SpamDetailsView: View {
    @EnvironmentObject var store: MailStore
    @ObservedObject private var filter = SpamFilter.shared
    let stopped: Int
    let received: Int
    let share: Double
    let close: () -> Void

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "nb_NO")
        f.dateFormat = "EEE"
        return f
    }()

    private static let timeFormat: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "nb_NO")
        f.unitsStyle = .short
        return f
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                Divider()
                perDay
                reasons
                domains
                recent
                Divider()
                filterStatus
                buttons
            }
            .padding(16)
        }
        .frame(width: 360)
        .frame(maxHeight: 620)
    }

    // MARK: Deler

    private var level: (title: String, color: Color) {
        let v = share / 0.5
        if v < 0.5 { return ("Lite spam", Theme.good) }
        if v < 0.75 { return ("En del spam", Priority.medium.color) }
        return ("Mye spam", Priority.high.color)
    }

    private var header: some View {
        HStack(spacing: 14) {
            SpamSpeedometer(value: min(share / 0.5, 1))
                .frame(width: 96, height: 54)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(Int((share * 100).rounded())) % spam")
                    .font(.system(size: 20, weight: .semibold))
                Text(level.title).font(.system(size: 12, weight: .medium)).foregroundColor(level.color)
                Text("\(stopped) av \(stopped + received) nye e-poster de siste 7 dagene ble stoppet.")
                    .font(.system(size: 11)).foregroundColor(Theme.neutralText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var perDay: some View {
        let days = Insights.perDay(.spam)
        let top = max(days.map(\.count).max() ?? 0, 1)
        return section("Stoppet per dag") {
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(days, id: \.day) { d in
                    VStack(spacing: 3) {
                        Text("\(d.count)").font(.system(size: 9)).foregroundColor(Theme.neutralText)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(d.count == 0 ? Theme.line : Priority.high.color.opacity(0.8))
                            .frame(height: max(3, CGFloat(d.count) / CGFloat(top) * 50))
                        Text(Self.dayFormat.string(from: d.day).replacingOccurrences(of: ".", with: ""))
                            .font(.system(size: 9.5)).foregroundColor(Theme.muted)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 80, alignment: .bottom)
        }
    }

    private var reasons: some View {
        let list = SpamStats.reasons()
        let total = max(list.reduce(0) { $0 + $1.count }, 1)
        return section("Hvorfor de ble stoppet") {
            if list.isEmpty {
                note("Ingen grunner registrert ennå. Grunnene telles fra og med denne versjonen.")
            } else {
                ForEach(list, id: \.reason) { r in
                    HStack(spacing: 8) {
                        Image(systemName: r.reason.symbol).frame(width: 16).foregroundColor(Theme.neutralText)
                        Text(r.reason.title).font(.system(size: 11.5))
                        Spacer()
                        Text("\(r.count)").font(.system(size: 11.5, weight: .medium))
                    }
                    bar(Double(r.count) / Double(total))
                }
            }
        }
    }

    private var domains: some View {
        let list = SpamStats.topDomains()
        return Group {
            if !list.isEmpty {
                section("Sender mest spam") {
                    ForEach(list, id: \.domain) { d in
                        HStack {
                            Text(d.domain).font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text("\(d.count)").font(.system(size: 11.5)).foregroundColor(Theme.neutralText)
                        }
                    }
                }
            }
        }
    }

    private var recent: some View {
        let list = Array(filter.log.prefix(8))
        return section("Sist stoppet") {
            if list.isEmpty {
                note("Ingenting er flyttet til søppelpost siden SentIQ startet.")
            } else {
                ForEach(list) { e in
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(MIME.displayName(from: e.from)).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                                Spacer(minLength: 4)
                                Text(Self.timeFormat.localizedString(for: e.date, relativeTo: Date()))
                                    .font(.system(size: 10)).foregroundColor(Theme.muted)
                            }
                            Text(e.subject.isEmpty ? "(uten emne)" : e.subject)
                                .font(.system(size: 11)).lineLimit(1)
                            Text(e.reason).font(.system(size: 10)).foregroundColor(Theme.neutralText)
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                        Button("Angre") { Task { await store.undoSpam([e]) } }
                            .controlSize(.small)
                            .help("Flytt tilbake til innboksen og lær at dette ikke er spam")
                    }
                    .padding(.vertical, 2)
                }
                if filter.log.count > list.count {
                    note("… og \(filter.log.count - list.count) til. Se Innstillinger → Spam.")
                }
            }
        }
    }

    private var filterStatus: some View {
        section("Filteret") {
            row("Styrke", filter.strength.label)
            row("Flytter selv", filter.autoMove ? "Ja" : "Nei")
            row("Lært av", "\(filter.spamCount) spam, \(filter.hamCount) vanlige")
            if !filter.isTrained {
                let need = Double(SpamFilter.minimumPerKind)
                let progress = (min(Double(filter.spamCount), need) + min(Double(filter.hamCount), need)) / (2 * need)
                bar(progress, color: Theme.accent)
                note("Filteret lærer fortsatt. Det trenger minst \(SpamFilter.minimumPerKind) av hvert slag før det bruker ordene i e-posten. Flytt spam til søppelpost for å lære det opp.")
            }
            row("Godkjente avsendere", "\(filter.allowedSenders.count)")
            row("Blokkerte avsendere", "\(filter.blockedSenders.count)")
            note("Alt skjer på Mac-en. Ingen e-post sendes noe sted for å sjekke spam.")
        }
    }

    private var buttons: some View {
        HStack {
            Button("Åpne søppelpost") {
                close()
                Task { await store.showCategory(.spam) }
            }
            Button("Sjekk innboksene nå") {
                Task { await store.checkInboxesForSpam() }
            }
            Spacer()
            Button {
                close()
                SettingsTab.open(SettingsTab.spam)
            } label: { Image(systemName: "gearshape") }
            .help("Innstillinger for spam")
        }
        .controlSize(.small)
    }

    // MARK: Byggeklosser

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.neutralText)
            content()
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.system(size: 11.5))
            Spacer()
            Text(value).font(.system(size: 11.5)).foregroundColor(Theme.neutralText)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 10.5)).foregroundColor(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func bar(_ value: Double, color: Color = Priority.high.color.opacity(0.75)) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                Capsule().fill(color).frame(width: g.size.width * CGFloat(max(0, min(1, value))))
            }
        }
        .frame(height: 4)
    }
}
