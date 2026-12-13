import SwiftUI

// Kategorier i innboksen: Viktig, Nyhetsbrev, Kvitteringer og Varsler. Sorteres automatisk på Mac-en
// ut fra avsender, emne og e-posthodene (ingenting sendes noe sted). Du kan flytte en avsender
// til en annen kategori, og det huskes.

enum MailCategory: String, CaseIterable, Identifiable, Codable {
    case important, newsletter, receipt, notification, other
    var id: String { rawValue }

    var title: String {
        switch self {
        case .important: return "Viktig"
        case .newsletter: return "Nyhetsbrev"
        case .receipt: return "Kvitteringer"
        case .notification: return "Varsler"
        case .other: return "Annet"
        }
    }

    var icon: String {
        switch self {
        case .important: return "star.circle"
        case .newsletter: return "newspaper"
        case .receipt: return "cart"
        case .notification: return "bell"
        case .other: return "tray"
        }
    }

    var color: Color {
        switch self {
        case .important: return Color(red: 0.85, green: 0.45, blue: 0.05)
        case .newsletter: return Color(red: 0.35, green: 0.45, blue: 0.85)
        case .receipt: return Color(red: 0.15, green: 0.6, blue: 0.4)
        case .notification: return Color(red: 0.55, green: 0.45, blue: 0.75)
        case .other: return Color.gray
        }
    }
}

enum Categorizer {
    static let receiptWords = ["kvittering", "receipt", "ordrebekreftelse", "ordre", "order", "bestilling",
                               "faktura", "invoice", "betaling", "payment", "takk for handelen", "takk for kjøpet",
                               "booking", "reservasjon", "billett", "ticket", "your purchase", "kjøpet ditt",
                               "orderbekräftelse", "kvitto", "levering", "delivery", "sendingen din", "pakken din",
                               "e-faktura", "efaktura", "avtalegiro"]
    static let notificationWords = ["engangskode", "verification code", "bekreftelseskode", "sikkerhetsvarsel",
                                    "security alert", "ny pålogging", "new sign-in", "new login", "passord",
                                    "password", "varsel", "notification", "påminnelse", "reminder", "kode:", "code:"]
    static let receiptSenders = ["vipps", "paypal", "klarna", "stripe", "apple.com", "posten", "bring", "postnord",
                                 "helthjem", "porterbuddy", "finn.no", "booking.com", "sas", "norwegian", "vy.no"]

    static func category(subject: String, from: String, isBulk: Bool, flagged: Bool, personal: Bool) -> MailCategory {
        let s = subject.lowercased()
        let addr = MIME.address(from: from).lowercased()
        if flagged { return .important }
        if receiptWords.contains(where: { s.contains($0) })
            || (receiptSenders.contains(where: { addr.contains($0) }) && !isBulkNewsletter(s, isBulk: isBulk)) {
            return .receipt
        }
        if personal && !isBulk && !AddressBook.isNoReply(addr) { return .important }
        if isBulk { return .newsletter }
        if AddressBook.isNoReply(addr) || notificationWords.contains(where: { s.contains($0) }) { return .notification }
        return .other
    }

    /// «Tilbud», «nyhetsbrev» o.l. fra en butikk er nyhetsbrev selv om butikken også sender kvitteringer.
    private static func isBulkNewsletter(_ s: String, isBulk: Bool) -> Bool {
        isBulk && ["tilbud", "nyhet", "newsletter", "kampanje", "salg", "sale", "rabatt", "%"].contains { s.contains($0) }
    }
}

extension MailStore {
    static let categoriesKey = "categories.v1"
    private static let senderCategoriesKey = "categories.senders.v1"

    var categoriesEnabled: Bool {
        (UserDefaults.standard.object(forKey: Self.categoriesKey) as? Bool) ?? true
    }

    /// Vises kategorilinja nå? (I innboksen, og ikke mens et søk vises.)
    var categoriesActive: Bool {
        categoriesEnabled && aiFilter == nil && (unified || selectedFolder.kind == .inbox)
    }

    /// Avsendere du selv har lagt i en kategori.
    private static var senderCategoryCache: [String: MailCategory]?

    var senderCategories: [String: MailCategory] {
        if let c = Self.senderCategoryCache { return c }
        let map = UserDefaults.standard.data(forKey: Self.senderCategoriesKey)
            .flatMap { try? JSONDecoder().decode([String: MailCategory].self, from: $0) } ?? [:]
        Self.senderCategoryCache = map
        return map
    }

    func setCategory(_ c: MailCategory?, forSenderOf uids: [UInt32]) {
        var map = senderCategories
        for uid in uids {
            guard let m = message(uid) else { continue }
            let a = MIME.address(from: m.from).lowercased()
            guard !a.isEmpty else { continue }
            map[a] = c
        }
        if let data = try? JSONEncoder().encode(map) { UserDefaults.standard.set(data, forKey: Self.senderCategoriesKey) }
        Self.senderCategoryCache = map
        objectWillChange.send()
    }

    func category(of m: MessageSummary) -> MailCategory {
        let addr = MIME.address(from: m.from).lowercased()
        if let own = senderCategories[addr] { return own }
        let personal = knownSenders.contains(addr) || trustedSenders.contains(addr)
            || (AddressBook.shared.contacts[addr]?.sent ?? 0) > 0
            || AddressBook.shared.contacts[addr]?.fromMac == true
        return Categorizer.category(subject: m.subject, from: m.from, isBulk: m.isBulk,
                                    flagged: m.flagged, personal: personal)
    }

    /// Antall uleste per kategori (blant e-postene som er lastet inn).
    var unreadPerCategory: [MailCategory: Int] {
        var out: [MailCategory: Int] = [:]
        for m in messages where !m.seen { out[category(of: m), default: 0] += 1 }
        return out
    }
}

/// Faner over innboksen: Alle · Viktig · Nyhetsbrev · Kvitteringer · Varsler · Annet.
struct CategoryBar: View {
    @EnvironmentObject var store: MailStore

    var body: some View {
        if store.categoriesActive {
            let unread = store.unreadPerCategory
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip(nil, title: "Alle", icon: "tray.2", count: 0)
                    ForEach(MailCategory.allCases) { c in
                        chip(c, title: c.title, icon: c.icon, count: unread[c] ?? 0)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
            }
            Divider()
        }
    }

    private func chip(_ c: MailCategory?, title: String, icon: String, count: Int) -> some View {
        let on = store.categoryFilter == c
        return Button {
            store.categoryFilter = c
            store.selectedUID = nil
            store.currentMessage = nil
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 10.5))
                Text(title).font(.system(size: 11.5, weight: on ? .semibold : .regular))
                if count > 0 {
                    Text("\(count)").font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(on ? Color.white.opacity(0.3) : (c?.color ?? Theme.accent).opacity(0.18)))
                }
            }
            .foregroundColor(on ? .white : Theme.neutralText)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Capsule().fill(on ? (c?.color ?? Theme.accent) : Theme.card))
            .overlay(Capsule().stroke(on ? Color.clear : Theme.line))
        }
        .buttonStyle(.plain)
        .help(c == nil ? "Vis all e-post i innboksen" : "Vis bare \(title.lowercased())")
    }
}

/// «Kategori»-undermeny ved høyreklikk.
struct CategoryMenuItems: View {
    @EnvironmentObject var store: MailStore
    let uids: [UInt32]

    var body: some View {
        if store.categoriesEnabled {
            Menu("Kategori for avsenderen") {
                ForEach(MailCategory.allCases) { c in
                    Button(c.title) { store.setCategory(c, forSenderOf: uids) }
                }
                Divider()
                Button("Sorter automatisk") { store.setCategory(nil, forSenderOf: uids) }
            }
        }
    }
}
