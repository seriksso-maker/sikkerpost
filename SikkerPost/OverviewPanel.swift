import SwiftUI

// Oversiktspanelet til høyre: uleste og prioritet, venter på deg, e-post per dag,
// kategorier, påminnelser og hva appen har gjort for deg (spam, regler, AI-utkast).
// Skrus av og på i Vis-menyen (⌥⌘6), med knappen øverst til høyre eller i Innstillinger.

struct OverviewPanel: View {
    @EnvironmentObject var store: MailStore
    @ObservedObject private var followUps = FollowUpStore.shared
    @AppStorage(OverviewPanel.confidenceKey) private var showConfidence = true
    static let confidenceKey = "overview.confidence.v1"

    var body: some View {
        let inbox = store.unified || store.selectedFolder.kind == .inbox
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Oversikt").font(.system(size: 14, weight: .bold))
                    Spacer()
                    Button { UserDefaults.standard.set(false, forKey: Panels.overview) } label: {
                        Image(systemName: "sidebar.right").foregroundColor(Theme.neutralText)
                    }
                    .buttonStyle(.borderless)
                    .help("Skjul oversikten (⌥⌘6)")
                }
                if inbox { inboxCard } else { folderNote }
                weekCard
                if inbox { categoriesCard }
                if inbox && showConfidence { confidenceCard }
                remindersCard
                automationCard
            }
            .padding(14)
        }
        .background(Theme.pane)
    }

    // MARK: Kort

    private var inboxCard: some View {
        let unread = store.unified ? store.allInboxesUnread : store.inboxUnread
        let counts = store.smartViewCounts
        return Card(title: store.unified ? "Alle innbokser" : "Innboks") {
            HStack(alignment: .top, spacing: 0) {
                BigNumber(value: unread, label: "Uleste", color: Theme.accent) {
                    store.smartView = nil
                    store.unreadOnly = true
                }
                BigNumber(value: counts[.important] ?? 0, label: "Prioritet", color: Priority.high.color) {
                    Task { await store.showSmartView(.important) }
                }
                BigNumber(value: counts[.waiting] ?? 0, label: "Venter", color: Theme.neutralText) {
                    Task { await store.showSmartView(.waiting) }
                }
            }
            Text("Prioritet = uleste P1 og P2. Venter = folk som venter på svar fra deg.")
                .font(.system(size: 10)).foregroundColor(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var folderNote: some View {
        Card(title: store.selectedFolder.displayName) {
            Text("Tallene for prioritet og kategorier vises når innboksen er åpen.")
                .font(.system(size: 11)).foregroundColor(Theme.neutralText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// E-post per dag de siste sju dagene (blant e-postene som er lastet inn).
    private var weekCard: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let days: [Date] = (0..<7).reversed().compactMap { cal.date(byAdding: .day, value: -$0, to: today) }
        var counts = Array(repeating: 0, count: 7)
        for m in store.messages {
            guard let d = m.date else { continue }
            let start = cal.startOfDay(for: d)
            if let i = days.firstIndex(of: start) { counts[i] += 1 }
        }
        let maxCount = max(counts.max() ?? 1, 1)
        let total = counts.reduce(0, +)
        return Card(title: "Mottatt siste 7 dager") {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(total)").font(.system(size: 22, weight: .semibold))
                Text("e-poster").font(.system(size: 11)).foregroundColor(Theme.neutralText)
            }
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(0..<7, id: \.self) { i in
                    VStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(i == 6 ? Theme.accent : Theme.accent.opacity(0.4))
                            .frame(height: max(3, CGFloat(counts[i]) / CGFloat(maxCount) * 44))
                            .help("\(counts[i]) e-poster")
                        Text(days[i].formatted(.dateTime.weekday(.narrow)))
                            .font(.system(size: 9)).foregroundColor(Theme.muted)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 60, alignment: .bottom)
        }
    }

    private var categoriesCard: some View {
        var counts: [MailCategory: Int] = [:]
        for m in store.messages { counts[store.category(of: m), default: 0] += 1 }
        let total = max(counts.values.reduce(0, +), 1)
        let top = counts.sorted { $0.value > $1.value }.prefix(5)
        return Card(title: "Kategorier") {
            if top.isEmpty {
                Text("Ingen e-post lastet inn ennå.").font(.system(size: 11)).foregroundColor(Theme.neutralText)
            }
            ForEach(top.map { CategoryShare(category: $0.key, count: $0.value) }) { share in
                let c = share.category
                let n = share.count
                Button { Task { await store.showCategory(c) } } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(c.title).font(.system(size: 11.5))
                            Spacer()
                            Text("\(Int((Double(n) / Double(total) * 100).rounded())) %")
                                .font(.system(size: 11)).foregroundColor(Theme.neutralText)
                        }
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.line)
                                Capsule().fill(c.color).frame(width: g.size.width * CGFloat(n) / CGFloat(total))
                            }
                        }
                        .frame(height: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!store.categoriesEnabled)
                .help("Vis \(c.title.lowercased())")
            }
        }
    }

    private var remindersCard: some View {
        let list = followUps.upcoming
        return Card(title: "Påminnelser") {
            if list.isEmpty {
                Text("Ingen påminnelser. Lag en fra «Foreslåtte handlinger» under en e-post, eller ved å høyreklikke i lista.")
                    .font(.system(size: 11)).foregroundColor(Theme.neutralText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(list.prefix(4)) { f in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: f.due < Date() ? "bell.badge.fill" : "bell")
                        .font(.system(size: 11))
                        .foregroundColor(f.due < Date() ? Priority.high.color : Theme.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.subject.isEmpty ? "(uten emne)" : f.subject)
                            .font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                        Text(LaterTimes.describe(f.due))
                            .font(.system(size: 10.5)).foregroundColor(Theme.neutralText)
                    }
                    Spacer(minLength: 2)
                    Button { followUps.remove(f) } label: {
                        Image(systemName: "checkmark.circle").foregroundColor(Theme.neutralText)
                    }
                    .buttonStyle(.borderless)
                    .help("Ferdig – fjern påminnelsen")
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    Task { await store.openFromNotification(accountEmail: f.accountEmail,
                                                            uid: f.serverUID == 0 ? nil : f.serverUID,
                                                            folder: f.folderPath) }
                }
            }
            if list.count > 4 {
                Button("Vis alle (\(list.count))") { Task { await store.showSmartView(.followUp) } }
                    .buttonStyle(.borderless).font(.system(size: 11))
            }
        }
    }

    /// AI-tillit: hvor sikker sorteringen i kategorier og prioritet er.
    private var confidenceCard: some View {
        let sum = store.confidenceSummary
        let pct = Int((sum.average * 100).rounded())
        let level = ConfidenceLevel.from(sum.average)
        return Card(title: "AI-tillit") {
            HStack(spacing: 14) {
                ZStack {
                    Circle().stroke(Theme.line, lineWidth: 7)
                    Circle().trim(from: 0, to: CGFloat(sum.average))
                        .stroke(level.color, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 58, height: 58)
                VStack(alignment: .leading, spacing: 1) {
                    Text(sum.total == 0 ? "–" : "\(pct) %").font(.system(size: 22, weight: .semibold))
                    Text(sum.total == 0 ? "Ingen e-post ennå" : "\(level.title) sikkerhet")
                        .font(.system(size: 10.5)).foregroundColor(Theme.neutralText)
                }
            }
            ForEach(ConfidenceLevel.allCases, id: \.self) { l in
                let n = sum.shares[l] ?? 0
                HStack(spacing: 6) {
                    Circle().fill(l.color).frame(width: 7, height: 7)
                    Text(l.title).font(.system(size: 11))
                    Spacer()
                    Text(sum.total == 0 ? "0 %" : "\(Int((Double(n) / Double(sum.total) * 100).rounded())) %")
                        .font(.system(size: 11)).foregroundColor(Theme.neutralText)
                }
            }
            Text("Hvor sikker sorteringen i kategorier og prioritet er, ut fra hvor sterke signalene er. Velger du kategori eller prioritet selv, blir den høy.")
                .font(.system(size: 10)).foregroundColor(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .help("Lav = e-posten havnet i «Annet» uten klare tegn. Høyreklikk og velg kategori eller prioritet for å rette.")
    }

    private var automationCard: some View {
        let spam = Insights.total(.spam)
        let rules = Insights.total(.rules)
        let drafts = Insights.total(.aiDrafts)
        let minutes = Insights.minutesSaved()
        return Card(title: "Automatisk hjelp, 7 dager") {
            HStack(spacing: 0) {
                SmallStat(value: "\(spam)", label: "Spam stoppet")
                SmallStat(value: "\(rules)", label: "Regler brukt")
            }
            HStack(spacing: 0) {
                SmallStat(value: "\(drafts)", label: "AI-utkast")
                SmallStat(value: minutes < 60 ? "\(minutes) min" : String(format: "%.1f t", Double(minutes) / 60),
                          label: "Tid spart (anslag)", color: Theme.good)
            }
        }
    }
}

// MARK: - Byggeklosser

private struct CategoryShare: Identifiable {
    let category: MailCategory
    let count: Int
    var id: String { category.rawValue }
}

private struct Card<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.neutralText)
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
    }
}

private struct BigNumber: View {
    let value: Int
    let label: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(value)").font(.system(size: 24, weight: .semibold)).foregroundColor(color)
                Text(label).font(.system(size: 10.5)).foregroundColor(Theme.neutralText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct SmallStat: View {
    let value: String
    let label: String
    var color: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 17, weight: .semibold)).foregroundColor(color)
            Text(label).font(.system(size: 10)).foregroundColor(Theme.neutralText).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
