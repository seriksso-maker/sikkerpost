import SwiftUI

// Kategorier i innboksen: Viktig, Nyhetsbrev, Kvitteringer og Varsler. Sorteres automatisk på Mac-en
// ut fra avsender, emne og e-posthodene (ingenting sendes noe sted). Du kan flytte en avsender
// til en annen kategori, og det huskes.

enum MailCategory: String, CaseIterable, Identifiable, Codable {
    case important, newsletter, receipt, bill, travel, social, notification, other, spam
    var id: String { rawValue }

    var title: String {
        switch self {
        case .important: return "Viktig"
        case .newsletter: return "Nyhetsbrev"
        case .receipt: return "Kvitteringer"
        case .bill: return "Regninger"
        case .travel: return "Reiser"
        case .social: return "Sosiale medier"
        case .notification: return "Varsler"
        case .other: return "Annet"
        case .spam: return "Spam"
        }
    }

    /// Kategoriene appen sorterer i (Spam er søppelpost-mappen, ikke en sortering).
    static var sortable: [MailCategory] { allCases.filter { $0 != .spam } }

    var icon: String {
        switch self {
        case .important: return "star.circle"
        case .newsletter: return "newspaper"
        case .receipt: return "cart"
        case .bill: return "doc.text"
        case .travel: return "airplane"
        case .social: return "person.2"
        case .notification: return "bell"
        case .other: return "tray"
        case .spam: return "xmark.bin"
        }
    }

    var color: Color {
        switch self {
        case .important: return Color(red: 0.85, green: 0.45, blue: 0.05)
        case .newsletter: return Color(red: 0.35, green: 0.45, blue: 0.85)
        case .receipt: return Color(red: 0.15, green: 0.6, blue: 0.4)
        case .bill: return Color(red: 0.8, green: 0.3, blue: 0.3)
        case .travel: return Color(red: 0.1, green: 0.55, blue: 0.75)
        case .social: return Color(red: 0.75, green: 0.35, blue: 0.6)
        case .notification: return Color(red: 0.55, green: 0.45, blue: 0.75)
        case .other: return Color.gray
        case .spam: return Color(red: 0.6, green: 0.35, blue: 0.2)
        }
    }
}

enum Categorizer {
    static let receiptWords = ["kvittering", "receipt", "ordrebekreftelse", "ordre", "order", "bestilling",
                               "betaling", "payment", "takk for handelen", "takk for kjøpet",
                               "booking", "reservasjon", "billett", "ticket", "your purchase", "kjøpet ditt",
                               "orderbekräftelse", "kvitto", "levering", "delivery", "sendingen din", "pakken din"]
    static let billWords = ["faktura", "invoice", "e-faktura", "efaktura", "avtalegiro", "forfall", "regning",
                            "betalingspåminnelse", "purring", "inkasso", "betalingsfrist", "due date", "kontoutskrift",
                            "strømregning", "nettleie"]
    static let travelWords = ["flyreise", "fly ", "flight", "boarding", "innsjekking", "check-in", "check in", "hotell",
                              "hotel", "reise", "reisen din", "your trip", "itinerary", "reiserute", "bestillingsnummer",
                              "billett", "leiebil", "car rental", "ferje", "ferry"]
    static let travelSenders = ["sas.", "flysas", "norwegian.", "wideroe", "widerøe", "airbnb", "booking.com", "hotels.com",
                                "expedia", "momondo", "strawberry", "thon", "scandic", "vy.no", "flytoget", "ryanair",
                                "klm", "lufthansa", "finnair", "colorline", "fjordline", "hurtigruten", "trip.com"]
    static let socialSenders = ["facebook", "facebookmail", "instagram", "linkedin", "twitter", "x.com", "tiktok",
                                "snapchat", "pinterest", "reddit", "strava", "youtube", "messenger", "whatsapp",
                                "discord", "threads.net", "mastodon", "bsky"]
    static let notificationWords = ["engangskode", "verification code", "bekreftelseskode", "sikkerhetsvarsel",
                                    "security alert", "ny pålogging", "new sign-in", "new login", "passord",
                                    "password", "varsel", "notification", "påminnelse", "reminder", "kode:", "code:"]
    static let receiptSenders = ["vipps", "paypal", "klarna", "stripe", "apple.com", "posten", "bring", "postnord",
                                 "helthjem", "porterbuddy", "finn.no"]

    static func category(subject: String, from: String, isBulk: Bool, flagged: Bool, personal: Bool) -> MailCategory {
        let s = subject.lowercased()
        let addr = MIME.address(from: from).lowercased()
        if flagged { return .important }
        if socialSenders.contains(where: { addr.contains($0) }) { return .social }
        if billWords.contains(where: { s.contains($0) }) { return .bill }
        if travelSenders.contains(where: { addr.contains($0) }) && !isBulkNewsletter(s, isBulk: isBulk)
            || travelWords.contains(where: { s.contains($0) }) && !isBulk {
            return .travel
        }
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

    /// Kategorilinja vises også i søppelpost (fanen «Spam»), så du ser hva filteret har stoppet.
    var showsCategoryBar: Bool {
        categoriesActive || (categoriesEnabled && aiFilter == nil && !unified && selectedFolder.kind == .junk)
    }

    /// Fanen «Spam»: viser søppelpost-mappen. De andre fanene går tilbake til innboksen.
    func showCategory(_ c: MailCategory?) async {
        if c == .spam {
            if let junk = folder(.junk), selectedFolder != junk || unified { await select(folder: junk) }
            return
        }
        if !unified && selectedFolder.kind != .inbox, let inbox = folder(.inbox) {
            await select(folder: inbox)
        }
        categoryFilter = c
        smartView = nil
        selectedUID = nil
        currentMessage = nil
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
        invalidateListCaches()
        objectWillChange.send()
    }

    func category(of m: MessageSummary) -> MailCategory {
        // Huskes per e-post til lista eller kategoriene endres (kalles for hver rad hver gang lista tegnes).
        let same = message(m.uid)?.from == m.from
        if same, let c = categoryCache[m.uid] { return c }
        let c = computeCategory(of: m)
        if same { categoryCache[m.uid] = c }
        return c
    }

    private func computeCategory(of m: MessageSummary) -> MailCategory {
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
        memoized("unreadPerCategory") {
            var out: [MailCategory: Int] = [:]
            for m in messages where !m.seen { out[category(of: m), default: 0] += 1 }
            return out
        }
    }

    /// Antall e-poster per kategori (blant e-postene som er lastet inn), til oversikten.
    var countPerCategory: [MailCategory: Int] {
        memoized("countPerCategory") {
            var out: [MailCategory: Int] = [:]
            for m in messages { out[category(of: m), default: 0] += 1 }
            return out
        }
    }
}

/// Faner over innboksen: Alle · Viktig · Nyhetsbrev · Kvitteringer · Varsler · Annet.
struct CategoryBar: View {
    @EnvironmentObject var store: MailStore

    var body: some View {
        if store.showsCategoryBar {
            let inJunk = !store.unified && store.selectedFolder.kind == .junk
            let unread = inJunk ? [:] : store.unreadPerCategory
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip(nil, title: "Alle", icon: "tray.2", count: 0, on: !inJunk && store.categoryFilter == nil)
                    ForEach(MailCategory.sortable) { c in
                        chip(c, title: c.title, icon: c.icon, count: unread[c] ?? 0, on: !inJunk && store.categoryFilter == c)
                    }
                    if let junk = store.folder(.junk) {
                        chip(.spam, title: "Spam", icon: MailCategory.spam.icon,
                             count: store.unreadCounts[junk.path] ?? 0, on: inJunk)
                            .help("Vis det spamfilteret har stoppet (søppelpost-mappen)")
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
            }
            Divider()
        }
    }

    private func chip(_ c: MailCategory?, title: String, icon: String, count: Int, on: Bool) -> some View {
        Button {
            Task { await store.showCategory(c) }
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
                ForEach(MailCategory.sortable) { c in
                    Button(c.title) { store.setCategory(c, forSenderOf: uids) }
                }
                Divider()
                Button("Sorter automatisk") { store.setCategory(nil, forSenderOf: uids) }
            }
        }
    }
}
