import SwiftUI

// Søk med filtre: avsender, mottaker, emne/tekst, dato fra–til, vedlegg, uleste, stjerne.
// Søket gjøres på serveren i mappen som vises (også i e-post som ikke er lastet inn ennå).

struct SearchCriteria: Equatable {
    var from = ""
    var to = ""
    var subject = ""
    var text = ""
    var useSince = false
    var since = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    var useBefore = false
    var before = Date()
    var hasAttachment = false
    var unreadOnly = false
    var flaggedOnly = false

    private func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isEmpty: Bool {
        clean(from).isEmpty && clean(to).isEmpty && clean(subject).isEmpty && clean(text).isEmpty
            && !useSince && !useBefore && !hasAttachment && !unreadOnly && !flaggedOnly
    }

    /// IMAP-datoer: «1-Dec-2026». BEFORE er «før denne dagen», så vi legger til én dag for å ta med til-datoen.
    static func imapDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d-MMM-yyyy"
        return f.string(from: d)
    }

    var terms: [IMAPClient.SearchTerm] {
        var t: [IMAPClient.SearchTerm] = []
        if !clean(from).isEmpty { t.append(.init(key: "FROM", value: clean(from))) }
        if !clean(to).isEmpty { t.append(.init(key: "TO", value: clean(to))) }
        if !clean(subject).isEmpty { t.append(.init(key: "SUBJECT", value: clean(subject))) }
        if !clean(text).isEmpty { t.append(.init(key: "TEXT", value: clean(text))) }
        if useSince { t.append(.init(key: "SINCE", value: Self.imapDate(Calendar.current.startOfDay(for: since)))) }
        if useBefore {
            let next = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: before)) ?? before
            t.append(.init(key: "BEFORE", value: Self.imapDate(next)))
        }
        if unreadOnly { t.append(.init(key: "UNSEEN")) }
        if flaggedOnly { t.append(.init(key: "FLAGGED")) }
        return t
    }

    /// Kort beskrivelse til stripa over lista.
    var label: String {
        var p: [String] = []
        let df = DateFormatter()
        df.dateFormat = "d.M.yy"
        if !clean(from).isEmpty { p.append("fra «\(clean(from))»") }
        if !clean(to).isEmpty { p.append("til «\(clean(to))»") }
        if !clean(subject).isEmpty { p.append("emne «\(clean(subject))»") }
        if !clean(text).isEmpty { p.append("«\(clean(text))»") }
        if useSince && useBefore { p.append("\(df.string(from: since))–\(df.string(from: before))") }
        else if useSince { p.append("etter \(df.string(from: since))") }
        else if useBefore { p.append("før \(df.string(from: before))") }
        if hasAttachment { p.append("med vedlegg") }
        if unreadOnly { p.append("uleste") }
        if flaggedOnly { p.append("med stjerne") }
        return "Søk: " + p.joined(separator: ", ")
    }
}

extension MailStore {
    /// Søker med filtre i mappen som vises. Lista viser bare treffene til du trykker «Vis alle».
    func advancedSearch(_ c: SearchCriteria) async {
        guard !c.isEmpty else { return }
        let folder = selectedFolder
        var found: [UInt32] = []
        let ok = await withClient { client in
            found = try await client.searchUIDs(folder.path, terms: c.terms)
            if c.hasAttachment {
                // Sjekk bare de nyeste 1000, ellers tar det for lang tid i store mapper.
                let newest = Array(found.sorted().suffix(1000))
                found = try await client.withAttachments(newest, in: folder.path)
            }
        }
        guard ok, folder == selectedFolder else { return }
        lastSearch = c
        searchText = ""
        unreadOnly = false
        selectedUID = nil
        currentMessage = nil
        aiFilter = AIFilter(folder: folder.path, uids: Set(found), label: c.label)
        if found.isEmpty {
            messages = []
        } else {
            await refresh()
        }
    }
}

/// Knappen med filtre ved siden av søkefeltet.
struct SearchFilterButton: View {
    @EnvironmentObject var store: MailStore
    @State private var show = false

    var body: some View {
        Button { show.toggle() } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 13))
                .foregroundColor(store.aiFilter != nil ? Theme.accent : Theme.neutralText)
        }
        .buttonStyle(.borderless)
        .help("Søk med filtre: avsender, dato, vedlegg …")
        .popover(isPresented: $show, arrowEdge: .bottom) {
            SearchFilterForm(criteria: store.lastSearch ?? SearchCriteria(from: "", text: store.searchText)) { c in
                show = false
                Task { await store.advancedSearch(c) }
            }
        }
    }
}

struct SearchFilterForm: View {
    @State var criteria: SearchCriteria
    let onSearch: (SearchCriteria) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Søk med filtre").font(.headline)
            fields
            HStack {
                Button("Nullstill") { criteria = SearchCriteria() }
                Spacer()
                Button("Søk") { onSearch(criteria) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(criteria.isEmpty)
            }
            Text("Søker i hele mappen som vises, på serveren.")
                .font(.caption).foregroundColor(Theme.neutralText)
        }
        .padding(16)
        .frame(width: 340)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("Fra") { RecipientField(text: $criteria.from, placeholder: "navn eller adresse", single: true, bordered: true) }
            row("Til") { RecipientField(text: $criteria.to, placeholder: "navn eller adresse", single: true, bordered: true) }
            row("Emne") { TextField("", text: $criteria.subject).textFieldStyle(.roundedBorder) }
            row("Tekst") { TextField("ord i e-posten", text: $criteria.text).textFieldStyle(.roundedBorder) }
            row("Fra dato") {
                HStack {
                    Toggle("", isOn: $criteria.useSince).labelsHidden()
                    DatePicker("", selection: $criteria.since, displayedComponents: .date)
                        .labelsHidden().disabled(!criteria.useSince)
                }
            }
            row("Til dato") {
                HStack {
                    Toggle("", isOn: $criteria.useBefore).labelsHidden()
                    DatePicker("", selection: $criteria.before, displayedComponents: .date)
                        .labelsHidden().disabled(!criteria.useBefore)
                }
            }
            Toggle("Har vedlegg", isOn: $criteria.hasAttachment)
            Toggle("Bare uleste", isOn: $criteria.unreadOnly)
            Toggle("Bare med stjerne", isOn: $criteria.flaggedOnly)
        }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label).frame(width: 62, alignment: .leading).foregroundColor(Theme.neutralText)
                .padding(.top, 3)
            content()
        }
        .font(.system(size: 12.5))
    }
}
