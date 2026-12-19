import Foundation
import AppKit
import SwiftUI
import Contacts

// Adressebok: adresser du har sendt til (fra Sendt-mappen og fra appen), avsendere i innboksen,
// og eventuelt kontaktene på Mac-en (bare hvis du slår det på). Brukes til autofullføring i Til/Kopi.
// Lagres lokalt i Application Support/MailPulse/contacts.json (bare navn og adresser).

struct Contact: Codable, Hashable, Identifiable {
    var email: String
    var name: String
    /// Hvor mange ganger du har sendt til adressen.
    var sent: Int = 0
    /// Hvor mange e-poster du har fått fra adressen.
    var received: Int = 0
    var last: Date = .distantPast
    /// Fra Kontakter-appen på Mac-en.
    var fromMac: Bool = false
    var id: String { email }

    /// Slik settes kontakten inn i Til-feltet.
    var formatted: String {
        let clean = name.replacingOccurrences(of: "[,;\"<>]", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return clean.isEmpty || clean.lowercased() == email ? email : "\(clean) <\(email)>"
    }

    var score: Double {
        let days = max(0, Date().timeIntervalSince(last) / 86_400)
        let recency = last == .distantPast ? 0 : max(0, 30 - days) / 3
        return Double(sent) * 4 + Double(min(received, 20)) + (fromMac ? 6 : 0) + recency
    }
}

@MainActor
final class AddressBook: ObservableObject {
    static let shared = AddressBook()

    @Published private(set) var contacts: [String: Contact] = [:]
    /// Hent også kontaktene på Mac-en (Kontakter-appen).
    @Published var useMacContacts: Bool = UserDefaults.standard.bool(forKey: "contacts.mac.v1") {
        didSet {
            UserDefaults.standard.set(useMacContacts, forKey: "contacts.mac.v1")
            if useMacContacts { Task { await importMacContacts() } } else { removeMacContacts() }
        }
    }
    @Published var macStatus: String?

    private var saveTask: Task<Void, Never>?
    /// E-poster som allerede er telt denne gangen appen kjører.
    private var seenIDs = Set<String>()

    private static var fileURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("MailPulse/contacts.json")  // intern mappe, beholdt fra MailPulse-tiden
    }

    private init() {
        if let url = Self.fileURL, let data = try? Data(contentsOf: url),
           let list = try? JSONDecoder().decode([Contact].self, from: data) {
            contacts = Dictionary(list.map { ($0.email, $0) }, uniquingKeysWith: { a, _ in a })
        }
        if useMacContacts { Task { await importMacContacts() } }
    }

    // MARK: Lære

    /// Adresser du har sendt til (fra «Til»/«Kopi»-hoder).
    func learnSent(header: String, date: Date? = nil) {
        for (name, email) in MIME.addressList(header) { bump(email: email, name: name, sent: 1, received: 0, date: date ?? Date()) }
    }

    /// Avsenderen av en e-post du har fått.
    func learnReceived(from: String, date: Date?, id: String = "") {
        if !id.isEmpty { guard seenIDs.insert(id).inserted else { return } }
        for (name, email) in MIME.addressList(from) { bump(email: email, name: name, sent: 0, received: 1, date: date ?? .distantPast) }
    }

    /// Sendt-mappen leses på nytt ved hver oppstart, så tellingen settes (ikke legges til).
    func importSentFolder(_ blocks: [(header: String, date: Date?)]) {
        var counts: [String: (name: String, n: Int, last: Date)] = [:]
        for b in blocks {
            for (name, email) in MIME.addressList(b.header) {
                var c = counts[email] ?? (name, 0, .distantPast)
                c.n += 1
                if !name.isEmpty { c.name = name }
                if let d = b.date, d > c.last { c.last = d }
                counts[email] = c
            }
        }
        for (email, c) in counts {
            var contact = contacts[email] ?? Contact(email: email, name: c.name)
            contact.sent = max(contact.sent, c.n)
            if contact.name.isEmpty || contact.name == email { contact.name = c.name }
            if c.last > contact.last { contact.last = c.last }
            contacts[email] = contact
        }
        scheduleSave()
    }

    private func bump(email: String, name: String, sent: Int, received: Int, date: Date) {
        let key = email.lowercased()
        guard key.contains("@"), !Self.isNoReply(key) || sent > 0 else { return }
        var c = contacts[key] ?? Contact(email: key, name: name)
        c.sent += sent
        c.received += received
        if !name.isEmpty && (c.name.isEmpty || c.name == key || (sent > 0 && !c.fromMac)) { c.name = name }
        if date > c.last { c.last = date }
        contacts[key] = c
        scheduleSave()
    }

    /// «noreply@…» og lignende er ikke noe man skriver til.
    nonisolated static func isNoReply(_ email: String) -> Bool {
        let local = email.split(separator: "@").first.map(String.init) ?? email
        return ["noreply", "no-reply", "donotreply", "do-not-reply", "mailer-daemon", "bounce", "notifications", "notification"]
            .contains { local.contains($0) }
    }

    func remove(_ email: String) {
        contacts[email] = nil
        scheduleSave()
    }

    func removeAll() {
        contacts = contacts.filter { $0.value.fromMac }.mapValues {
            var c = $0; c.sent = 0; c.received = 0; c.last = .distantPast; return c
        }
        scheduleSave()
    }

    // MARK: Forslag

    /// De beste treffene for det du har skrevet (navn eller adresse).
    func suggestions(for query: String, excluding: Set<String> = [], limit: Int = 6) -> [Contact] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        var hits: [(Contact, Double)] = []
        for c in contacts.values where !excluding.contains(c.email) {
            let name = c.name.lowercased()
            var match = 0.0
            if c.email.hasPrefix(q) || name.hasPrefix(q) { match = 3 }
            else if name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "." }).contains(where: { $0.hasPrefix(q) }) { match = 2 }
            else if c.email.split(separator: "@").last?.hasPrefix(q) == true { match = 1.5 }
            else if q.count >= 3 && (c.email.contains(q) || name.contains(q)) { match = 1 }
            guard match > 0 else { continue }
            // Adresser du bare har fått e-post fra, foreslås bare ved godt treff.
            if c.sent == 0 && !c.fromMac && match < 2 { continue }
            hits.append((c, match * 10 + c.score))
        }
        return hits.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// Navnet vi kjenner for en adresse (til kontaktpanelet o.l.).
    func name(for email: String) -> String? {
        contacts[email.lowercased()].map(\.name).flatMap { $0.isEmpty ? nil : $0 }
    }

    var sortedContacts: [Contact] {
        contacts.values.filter { $0.sent > 0 || $0.fromMac || $0.received > 1 }
            .sorted { $0.score > $1.score }
    }

    // MARK: Kontakter på Mac-en

    func importMacContacts() async {
        let store = CNContactStore()
        let granted: Bool
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: granted = true
        case .notDetermined: granted = (try? await store.requestAccess(for: .contacts)) ?? false
        default: granted = false
        }
        guard granted else {
            macStatus = "SentIQ har ikke tilgang til Kontakter. Slå det på i Systeminnstillinger → Personvern og sikkerhet → Kontakter."
            return
        }
        let found: [(String, String)] = await Task.detached(priority: .utility) {
            var out: [(String, String)] = []
            let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey,
                        CNContactEmailAddressesKey] as [CNKeyDescriptor]
            let req = CNContactFetchRequest(keysToFetch: keys)
            try? store.enumerateContacts(with: req) { c, _ in
                var name = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                if name.isEmpty { name = c.organizationName }
                for e in c.emailAddresses { out.append((name, (e.value as String).lowercased())) }
            }
            return out
        }.value
        for (name, email) in found where email.contains("@") {
            var c = contacts[email] ?? Contact(email: email, name: name)
            c.fromMac = true
            if !name.isEmpty { c.name = name }
            contacts[email] = c
        }
        macStatus = "Hentet \(found.count) adresser fra Kontakter."
        scheduleSave()
    }

    private func removeMacContacts() {
        for (k, c) in contacts where c.fromMac {
            if c.sent == 0 && c.received == 0 { contacts[k] = nil } else { contacts[k]?.fromMac = false }
        }
        macStatus = nil
        scheduleSave()
    }

    // MARK: Lagring

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self.save()
        }
    }

    func save() {
        guard let url = Self.fileURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Kontakter fra Mac-en lagres ikke (de hentes på nytt), bare det appen har lært selv.
        let list = contacts.values.filter { $0.sent > 0 || $0.received > 0 }.map { c -> Contact in
            var c = c; c.fromMac = false; return c
        }
        // Skrives i bakgrunnen, så lista ikke hakker.
        Self.saveQueue.async {
            if let data = try? JSONEncoder().encode(list) { try? data.write(to: url, options: .atomic) }
        }
    }

    private static let saveQueue = DispatchQueue(label: "SentIQ.addressbook.save", qos: .utility)
}

extension MIME {
    /// «Ola Nordmann <ola@x.no>, "Kari, AS" <kari@y.no>, per@z.no» → [(navn, adresse)].
    static func addressList(_ s: String) -> [(name: String, email: String)] {
        var parts: [String] = []
        var current = ""
        var inQuotes = false, inAngle = false
        for ch in s {
            switch ch {
            case "\"": inQuotes.toggle(); current.append(ch)
            case "<": inAngle = true; current.append(ch)
            case ">": inAngle = false; current.append(ch)
            case ",", ";":
                if inQuotes || inAngle { current.append(ch) } else { parts.append(current); current = "" }
            default: current.append(ch)
            }
        }
        parts.append(current)
        var out: [(String, String)] = []
        for p in parts {
            let t = p.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { continue }
            let email = address(from: t).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            guard email.contains("@"), !email.contains(" ") else { continue }
            var name = t.contains("<") ? displayName(from: t) : ""
            name = name.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            if name.lowercased() == email { name = "" }
            out.append((name, email))
        }
        return out
    }
}

// MARK: - Mottakerfelt med autofullføring

/// Til/Kopi-felt som foreslår adresser mens du skriver. ↑/↓ velger, ↩ eller ⇥ setter inn, Esc lukker.
struct RecipientField: View {
    @Binding var text: String
    var placeholder: String = ""
    /// Bare én adresse (f.eks. i søk): forslaget settes inn som ren adresse, uten komma etter.
    var single = false
    var bordered = false
    @ObservedObject private var book = AddressBook.shared
    @State private var highlighted = 0
    @State private var focused = false
    @State private var dismissed = false

    /// Det du skriver nå (etter siste komma).
    private var token: String {
        let parts = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "," || $0 == ";" })
        return parts.last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    private var suggestions: [Contact] {
        guard focused, !dismissed, !token.isEmpty, !token.contains("<") else { return [] }
        let already = Set(MIME.addressList(text).map(\.email))
        return book.suggestions(for: token, excluding: already)
    }

    var body: some View {
        let list = suggestions
        VStack(alignment: .leading, spacing: 0) {
            AutoCompleteTextField(text: $text, placeholder: placeholder, bordered: bordered,
                                  onFocus: { f in
                                      if f { focused = true } else {
                                          // Litt forsinket, så et klikk på et forslag rekker å virke.
                                          DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { focused = false }
                                      }
                                  },
                                  onEdit: { dismissed = false; highlighted = 0 },
                                  onCommand: { cmd in handle(cmd, list) })
            if !list.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.email) { i, c in
                        Button { accept(c) } label: {
                            HStack(spacing: 8) {
                                SenderAvatar(name: c.name.isEmpty ? c.email : c.name, suspicious: false, size: 22)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(c.name.isEmpty ? c.email : c.name)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                    if !c.name.isEmpty {
                                        Text(c.email).font(.system(size: 11)).foregroundColor(Theme.neutralText).lineLimit(1)
                                    }
                                }
                                Spacer()
                                if c.fromMac {
                                    Image(systemName: "person.crop.circle").font(.system(size: 11)).foregroundColor(Theme.muted)
                                        .help("Fra Kontakter")
                                }
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 5).fill(i == highlighted ? Theme.accentSoft : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.line))
                .padding(.top, 4)
            }
        }
    }

    private func handle(_ cmd: AutoCompleteTextField.Command, _ list: [Contact]) -> Bool {
        guard !list.isEmpty else { return false }
        switch cmd {
        case .down: highlighted = min(highlighted + 1, list.count - 1); return true
        case .up: highlighted = max(highlighted - 1, 0); return true
        case .accept: accept(list[min(highlighted, list.count - 1)]); return true
        case .cancel: dismissed = true; return true
        }
    }

    private func accept(_ c: Contact) {
        if single {
            text = c.email
            dismissed = true
            return
        }
        var parts = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.isEmpty { parts = [""] }
        parts[parts.count - 1] = c.formatted
        text = parts.filter { !$0.isEmpty }.joined(separator: ", ") + ", "
        highlighted = 0
    }
}

/// NSTextField som sender ↑/↓/↩/⇥/Esc videre, så forslagslista kan styres med tastaturet.
struct AutoCompleteTextField: NSViewRepresentable {
    enum Command { case up, down, accept, cancel }

    @Binding var text: String
    var placeholder: String
    var bordered = false
    var onFocus: (Bool) -> Void
    var onEdit: () -> Void
    /// true = tasten er brukt (vanlig oppførsel stoppes).
    var onCommand: (Command) -> Bool

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField()
        if bordered {
            f.isBezeled = true
            f.bezelStyle = .roundedBezel
        } else {
            f.isBordered = false
            f.drawsBackground = false
            f.focusRingType = .none
        }
        f.font = .systemFont(ofSize: 13)
        f.placeholderString = placeholder
        f.lineBreakMode = .byTruncatingHead
        f.cell?.isScrollable = true
        f.cell?.wraps = false
        f.delegate = context.coordinator
        f.stringValue = text
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text {
            f.stringValue = text
            // Markøren til slutten etter at et forslag er satt inn.
            if let editor = f.currentEditor() { editor.selectedRange = NSRange(location: (text as NSString).length, length: 0) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AutoCompleteTextField
        init(_ p: AutoCompleteTextField) { parent = p }

        func controlTextDidBeginEditing(_ obj: Notification) { parent.onFocus(true) }
        func controlTextDidEndEditing(_ obj: Notification) { parent.onFocus(false) }

        func controlTextDidChange(_ obj: Notification) {
            guard let f = obj.object as? NSTextField else { return }
            parent.text = f.stringValue
            parent.onFocus(true)
            parent.onEdit()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            switch sel {
            case #selector(NSResponder.moveDown(_:)): return parent.onCommand(.down)
            case #selector(NSResponder.moveUp(_:)): return parent.onCommand(.up)
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
                return parent.onCommand(.accept)
            case #selector(NSResponder.cancelOperation(_:)): return parent.onCommand(.cancel)
            default: return false
            }
        }
    }
}

// MARK: - Innstillinger → Adressebok

struct AddressBookSettings: View {
    @ObservedObject private var book = AddressBook.shared
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Bruk også kontaktene på Mac-en (Kontakter-appen)", isOn: $book.useMacContacts)
            if let s = book.macStatus {
                Text(s).font(.caption).foregroundColor(Theme.neutralText).fixedSize(horizontal: false, vertical: true)
            }
            Text("Når du skriver i Til eller Kopi, foreslår SentIQ adresser du har sendt til, folk som har skrevet til deg, og (hvis du slår det på) kontaktene dine. Adressene lagres bare på denne Mac-en.")
                .font(.caption).foregroundColor(Theme.neutralText).fixedSize(horizontal: false, vertical: true)
            TextField("Søk i adresseboka", text: $filter).textFieldStyle(.roundedBorder)
            List {
                ForEach(book.sortedContacts.filter { filter.isEmpty || $0.email.contains(filter.lowercased()) || $0.name.lowercased().contains(filter.lowercased()) }.prefix(300)) { c in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.name.isEmpty ? c.email : c.name).font(.system(size: 12.5))
                            if !c.name.isEmpty { Text(c.email).font(.system(size: 11)).foregroundColor(Theme.neutralText) }
                        }
                        Spacer()
                        if c.sent > 0 { Text("sendt \(c.sent)").font(.system(size: 10.5)).foregroundColor(Theme.neutralText) }
                        Button { book.remove(c.email) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("Fjern fra forslagene")
                    }
                }
            }
            .frame(height: 220)
            HStack {
                Text("\(book.sortedContacts.count) adresser").font(.caption).foregroundColor(Theme.neutralText)
                Spacer()
                Button("Tøm adresseboka") { book.removeAll() }
            }
        }
        .padding(16)
    }
}
