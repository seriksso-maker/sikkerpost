import SwiftUI

// Oversiktspanelet til høyre: uleste og prioritet, venter på deg, e-post per dag,
// kategorier, påminnelser og hva appen har gjort for deg (spam, regler, AI-utkast).
// Skrus av og på i Vis-menyen (⌥⌘6), med knappen øverst til høyre eller i Innstillinger.

struct OverviewPanel: View {
    @EnvironmentObject var store: MailStore
    @ObservedObject private var followUps = FollowUpStore.shared
    @AppStorage(OverviewPanel.confidenceKey) private var showConfidence = true
    static let confidenceKey = "overview.confidence.v1"
    @AppStorage(OverviewPanel.spamGaugeKey) private var showSpamGauge = true
    static let spamGaugeKey = "overview.spamGauge.v1"
    @ObservedObject private var spamFilter = SpamFilter.shared
    @State private var showSpamDetails = false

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
                if AppDesign.current.navySidebar { IntelligenceCard() }
                if inbox { inboxCard } else { folderNote }
                weekCard
                if inbox { categoriesCard }
                if inbox && showConfidence { confidenceCard } else if showSpamGauge { spamCard }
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
        let counts = store.countPerCategory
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
        return Card(title: showSpamGauge ? "AI-tillit og spamdeteksjon" : "AI-tillit") {
            HStack(alignment: .top, spacing: 10) {
            if showSpamGauge {
                VStack(spacing: 2) {
                    ZStack {
                        Circle().stroke(Theme.line, lineWidth: 6)
                        Circle().trim(from: 0, to: CGFloat(sum.average))
                            .stroke(level.color, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text(sum.total == 0 ? "–" : "\(pct) %").font(.system(size: 13, weight: .semibold))
                    }
                    .frame(width: 50, height: 50)
                    Text("AI-tillit").font(.system(size: 13, weight: .semibold))
                    Text(sum.total == 0 ? "Ingen e-post" : "\(level.title) sikkerhet")
                        .font(.system(size: 10)).foregroundColor(Theme.neutralText)
                }
                .frame(maxWidth: .infinity)
            } else {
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
            }
            if showSpamGauge {
                Rectangle().fill(Theme.line).frame(width: 1, height: 64)
                spamGauge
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
            if showSpamGauge {
                Text(spamStatusLine)
                    .font(.system(size: 10)).foregroundColor(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help("Lav = e-posten havnet i «Annet» uten klare tegn. Høyreklikk og velg kategori eller prioritet for å rette.")
    }

    // MARK: Spamdeteksjon

    /// Andelen ny e-post de siste 7 dagene som spamfilteret stoppet.
    private var spamStats: (stopped: Int, received: Int, share: Double) {
        let stopped = Insights.total(.spam)
        let since = Date().addingTimeInterval(-7 * 86_400)
        let received = store.messages.filter { ($0.date ?? .distantPast) >= since }.count
        let total = stopped + received
        return (stopped, received, total == 0 ? 0 : Double(stopped) / Double(total))
    }

    /// Klikk på måleren viser mer om spam (SpamDetailsView).
    private var spamGauge: some View {
        let st = spamStats
        return Button { showSpamDetails.toggle() } label: {
            VStack(spacing: 2) {
                SpamSpeedometer(value: min(st.share / 0.5, 1))
                    .frame(width: 78, height: 44)
                Text("\(Int((st.share * 100).rounded())) % spam")
                    .font(.system(size: 13, weight: .semibold))
                Text("\(st.stopped) stoppet, 7 d")
                    .font(.system(size: 10)).foregroundColor(Theme.neutralText)
                HStack(spacing: 2) {
                    Text("Detaljer")
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                }
                .font(.system(size: 10)).foregroundColor(Theme.accent)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(spamHelp + " Klikk for mer.")
        .popover(isPresented: $showSpamDetails, arrowEdge: .leading) {
            SpamDetailsView(stopped: st.stopped, received: st.received, share: st.share) {
                showSpamDetails = false
            }
            .environmentObject(store)
        }
    }

    private var spamStatusLine: String {
        let f = spamFilter
        var parts = ["Spamfilter: \(f.strength.label)"]
        parts.append(f.isTrained ? "trent på \(f.spamCount) spam og \(f.hamCount) vanlige"
                                 : "lærer fortsatt (\(min(f.spamCount, SpamFilter.minimumPerKind)) av \(SpamFilter.minimumPerKind) spam)")
        if !f.autoMove { parts.append("flytter ikke selv") }
        return parts.joined(separator: ", ") + "."
    }

    private var spamHelp: String {
        "Måleren viser hvor stor del av ny e-post de siste 7 dagene som spamfilteret stoppet (helt til høyre = 50 % eller mer). Filteret ligger på Mac-en og lærer når du flytter e-post til eller fra søppelpost."
    }

    private var spamCard: some View {
        Card(title: "Spamdeteksjon") {
            HStack(spacing: 12) {
                spamGauge
            }
            Text(spamStatusLine)
                .font(.system(size: 10)).foregroundColor(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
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

/// Halvsirkel-måler (speedometer) med grønn, gul og rød sone og en viser.
struct SpamSpeedometer: View {
    /// 0–1, fra venstre til høyre.
    let value: Double

    var body: some View {
        GeometryReader { g in
            let w = min(g.size.width, g.size.height * 2)
            let r = w / 2 - 5
            let center = CGPoint(x: g.size.width / 2, y: g.size.height - 2)
            ZStack {
                arc(0.5, 0.75, Theme.good, r: r, center: center)
                arc(0.75, 0.875, Priority.medium.color, r: r, center: center)
                arc(0.875, 1.0, Priority.high.color, r: r, center: center)
                Path { p in
                    let angle = Angle.degrees(180 + 180 * max(0, min(1, value))).radians
                    p.move(to: center)
                    p.addLine(to: CGPoint(x: center.x + cos(angle) * (r - 4), y: center.y + sin(angle) * (r - 4)))
                }
                .stroke(Color.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                Circle().fill(Color.primary).frame(width: 7, height: 7).position(center)
            }
        }
        .accessibilityLabel("Spammåler \(Int(value * 50)) prosent")
    }

    private func arc(_ from: Double, _ to: Double, _ color: Color, r: CGFloat, center: CGPoint) -> some View {
        Path { p in
            p.addArc(center: center, radius: r, startAngle: .degrees(360 * from), endAngle: .degrees(360 * to), clockwise: false)
        }
        .stroke(color, style: StrokeStyle(lineWidth: 6, lineCap: .butt))
    }
}

/// «SentIQ Intelligence» øverst i oversikten (utseendet «SentIQ»): kort oppsummering av e-posten
/// som er åpen, laget på Mac-en (ingenting sendes ut), og snarveier til vanlige handlinger.
struct IntelligenceCard: View {
    @EnvironmentObject var store: MailStore

    var body: some View {
        let m = store.selection.count <= 1 ? store.currentMessage : nil
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "sparkles")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Theme.aiAccent)
                Text("SentIQ Intelligence").font(.system(size: 14, weight: .bold))
            }
            Text("AI-oppsummering").font(.system(size: 12, weight: .semibold))
            Text(summary(m))
                .font(.system(size: 11.5))
                .foregroundColor(m == nil ? Theme.neutralText : .primary)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.aiAccent.opacity(0.09)))
                .help("Laget på Mac-en av de viktigste setningene. Ingenting sendes ut.")
            VStack(alignment: .leading, spacing: 2) {
                action("Svar", icon: "arrowshape.turn.up.left", disabled: m == nil) { store.reply() }
                action("Svar alle", icon: "arrowshape.turn.up.left.2", disabled: m == nil) { store.replyAll() }
                action("Påminn meg i morgen", icon: "checklist", disabled: m == nil) {
                    guard let m else { return }
                    let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                    let nine = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
                    store.remind(about: m, at: nine)
                }
                action("Arkiver", icon: "archivebox",
                       disabled: m == nil || store.folder(.archive) == nil || store.selectedFolder.kind == .archive) {
                    Task { await store.archiveCurrent() }
                }
                action("Spør AI-assistenten", icon: "wand.and.stars", disabled: false) { store.showAssistant = true }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.aiSoft))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.aiAccent.opacity(0.18)))
    }

    private func summary(_ m: MessageBody?) -> String {
        guard let m else { return "Velg en e-post, så vises en kort oppsummering her." }
        // Oppsummeringen huskes, så den ikke lages på nytt hver gang panelet tegnes.
        let key = m.messageID.isEmpty ? m.subject + (m.date?.description ?? "") : m.messageID
        if let hit = Self.cache[key] { return hit }
        let text = m.plainText ?? HTMLText.strip(m.html ?? "")
        let s = LocalSummarizer.summarize(text, count: 2)
        let result = s.isEmpty ? (m.subject.isEmpty ? "Ingen tekst å oppsummere." : m.subject) : s
        if Self.cache.count > 200 { Self.cache.removeAll() }
        Self.cache[key] = result
        return result
    }
    private static var cache: [String: String] = [:]

    private func action(_ title: String, icon: String, disabled: Bool, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.system(size: 12)).frame(width: 18)
                    .foregroundColor(disabled ? Theme.muted : Theme.aiAccent)
                Text(title).font(.system(size: 12))
                    .foregroundColor(disabled ? Theme.muted : .primary)
                Spacer()
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}
