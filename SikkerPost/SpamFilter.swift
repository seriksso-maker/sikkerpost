import Foundation
import CryptoKit
import SwiftUI

/// Hvorfor en e-post ble (eller ikke ble) regnet som spam.
struct SpamVerdict {
    let isSpam: Bool
    /// 0–1, hvor sikker filteret er på at det er spam.
    let score: Double
    let reason: String
    var kind: SpamReason = .none
}

/// Hovedgrunnen til at en e-post ble regnet som spam (brukes i spamdetaljene).
enum SpamReason: String, CaseIterable {
    case learned, blocked, forged, server, none
    var title: String {
        switch self {
        case .learned: return "Ligner spam du har merket"
        case .blocked: return "Avsender du har blokkert"
        case .forged: return "Forfalsket avsender"
        case .server: return "Merket av e-postserveren"
        case .none: return "Annet"
        }
    }
    var symbol: String {
        switch self {
        case .learned: return "brain"
        case .blocked: return "hand.raised"
        case .forged: return "exclamationmark.shield"
        case .server: return "server.rack"
        case .none: return "questionmark.circle"
        }
    }
}

/// En e-post som spamfilteret flyttet til søppelpost. Holdes bare i minnet (vises i Innstillinger → Spam).
struct SpamLogEntry: Identifiable, Equatable {
    let id = UUID()
    let accountEmail: String
    let junkPath: String
    let messageID: String
    let from: String
    let subject: String
    let reason: String
    let date: Date
    var kind: SpamReason = .none
    /// 0–1, hvor sikker filteret var.
    var score: Double = 0
}

/// Et lokalt, selvlærende spamfilter (Bayes-filter, samme prinsipp som i SpamAssassin og Thunderbird).
///
/// Alt skjer på Macen. Ingen e-post sendes noe sted. Filteret lærer av det du selv gjør:
/// flytter du en e-post til søppelpost, lærer det «spam»; flytter du den ut igjen («Ikke spam»), lærer det «ikke spam».
/// Første gang en konto kobles til, lærer det av det som allerede ligger i søppelpost og av lest e-post i innboksen.
///
/// Det som lagres på disken er bare tellere for ord og avsendere, og ordene lagres som sjekksummer (SHA-256),
/// så ingen kan lese e-posten din ut av fila.
@MainActor
final class SpamFilter: ObservableObject {
    static let shared = SpamFilter()

    /// Hvor lett filteret flytter e-post.
    enum Strength: Int, CaseIterable, Identifiable {
        case careful = 0, normal = 1, strict = 2
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .careful: return "Forsiktig"
            case .normal: return "Normal"
            case .strict: return "Streng"
            }
        }
        var threshold: Double {
            switch self {
            case .careful: return 0.97
            case .normal: return 0.9
            case .strict: return 0.75
            }
        }
    }

    @Published var autoMove: Bool = (UserDefaults.standard.object(forKey: "spam.auto.v1") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(autoMove, forKey: "spam.auto.v1") }
    }
    @Published var strength: Strength = Strength(rawValue: (UserDefaults.standard.object(forKey: "spam.level.v1") as? Int) ?? 1) ?? .normal {
        didSet { UserDefaults.standard.set(strength.rawValue, forKey: "spam.level.v1") }
    }
    /// Avsendere du har sagt ikke er spam, og avsendere du har merket som spam.
    @Published private(set) var allowedSenders: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "spam.allowed.v1") ?? [])
    @Published private(set) var blockedSenders: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "spam.blocked.v1") ?? [])
    /// Antall e-poster filteret har lært av.
    @Published private(set) var spamCount = 0
    @Published private(set) var hamCount = 0
    /// Det filteret har flyttet siden appen startet (nyeste først).
    @Published var log: [SpamLogEntry] = []

    /// Filteret bruker ordtellingen først når det har sett nok av begge slag.
    static let minimumPerKind = 10
    var isTrained: Bool { spamCount >= Self.minimumPerKind && hamCount >= Self.minimumPerKind }

    private struct Counts: Codable {
        var s: Int
        var h: Int
    }

    private struct Stored: Codable {
        var spamCount: Int
        var hamCount: Int
        var tokens: [String: Counts]
        /// E-poster det er lært av (sjekksum → spam?), så samme e-post ikke telles to ganger.
        var trained: [String: Bool]
        /// Kontoer som har lært av mappene sine første gang.
        var bootstrapped: [String]
        /// Høyeste UID i innboksen som er sjekket, per konto.
        var watermark: [String: UInt32]
    }

    private var tokens: [String: Counts] = [:]
    private var trained: [String: Bool] = [:]
    private var bootstrapped: Set<String> = []
    private var watermark: [String: UInt32] = [:]
    private var saveTask: Task<Void, Never>?

    private init() { load() }

    // MARK: - Vurdere

    /// Er e-posten spam? `known` er adresser du har sendt e-post til, `trusted` er de du har godkjent.
    func verdict(for m: MessageSummary, known: Set<String>, trusted: Set<String>) -> SpamVerdict {
        let address = MIME.address(from: m.from).lowercased()
        if trusted.contains(address) {
            return SpamVerdict(isSpam: false, score: 0, reason: "Du har godkjent avsenderen.")
        }
        if known.contains(address) {
            return SpamVerdict(isSpam: false, score: 0, reason: "Du har sendt e-post til avsenderen før.")
        }
        if allowedSenders.contains(address) {
            return SpamVerdict(isSpam: false, score: 0, reason: "Du har sagt at e-post fra avsenderen ikke er spam.")
        }
        if blockedSenders.contains(address) {
            return SpamVerdict(isSpam: true, score: 1, reason: "Du har merket e-post fra \(address) som spam før.", kind: .blocked)
        }

        let safety = Safety.assess(from: m.from, replyTo: m.replyTo, subject: m.subject, authResults: m.authResults,
                                   known: known, trusted: trusted)
        let score = probability(Self.tokens(for: m))
        let threshold = strength.threshold

        if let score, score >= threshold {
            return SpamVerdict(isSpam: true, score: score,
                               reason: "Ligner e-post du har merket som spam (\(Int((score * 100).rounded())) % sikker).",
                               kind: .learned)
        }
        // Forfalsket avsender og flere faresignaler: spam selv om filteret ikke har lært nok ennå.
        if safety.auth == .fail {
            let warnings = safety.reasons.count - (safety.reasons.last?.hasPrefix("Du har ikke sendt") == true ? 1 : 0)
            if warnings >= 2 || (score ?? 0.5) >= 0.6 || (m.serverSaysSpam && strength != .careful) {
                return SpamVerdict(isSpam: true, score: max(score ?? 0, 0.9),
                                   reason: "Avsenderen ser forfalsket ut: " + (safety.reasons.first ?? ""), kind: .forged)
            }
        }
        // E-postserveren har selv merket den som spam (gjelder ikke Gmail, som flytter selv).
        if m.serverSaysSpam && strength != .careful && (score ?? 0.5) >= 0.4 {
            return SpamVerdict(isSpam: true, score: max(score ?? 0, 0.8),
                               reason: "E-postserveren har merket den som spam.", kind: .server)
        }
        return SpamVerdict(isSpam: false, score: score ?? 0, reason: "")
    }

    /// Sannsynligheten for spam (Robinson/Fisher), eller nil hvis filteret ikke har lært nok ennå.
    private func probability(_ words: Set<String>) -> Double? {
        guard isTrained else { return nil }
        var fs: [Double] = []
        for w in words {
            guard let c = tokens[Self.key(w)] else { continue }
            let sf = Double(c.s) / Double(spamCount)
            let hf = Double(c.h) / Double(hamCount)
            guard sf + hf > 0 else { continue }
            let p = sf / (sf + hf)
            let n = Double(c.s + c.h)
            let f = (0.45 * 0.5 + n * p) / (0.45 + n)
            if abs(f - 0.5) >= 0.1 { fs.append(min(0.99, max(0.01, f))) }
        }
        guard !fs.isEmpty else { return 0.5 }
        let strongest = fs.sorted { abs($0 - 0.5) > abs($1 - 0.5) }.prefix(150)
        var lnSpam = 0.0, lnHam = 0.0
        for f in strongest {
            lnSpam += Foundation.log(1 - f)
            lnHam += Foundation.log(f)
        }
        let n = strongest.count
        let s = 1 - Self.chi2Q(-2 * lnSpam, 2 * n)
        let h = 1 - Self.chi2Q(-2 * lnHam, 2 * n)
        return (s - h + 1) / 2
    }

    private static func chi2Q(_ x2: Double, _ v: Int) -> Double {
        guard v >= 2 else { return 1 }
        let m = x2 / 2
        var term = exp(-m)
        var sum = term
        var i = 1
        while i < v / 2 {
            term *= m / Double(i)
            sum += term
            i += 1
        }
        return min(sum, 1)
    }

    // MARK: - Lære

    /// Lærer av e-poster du har merket. `spam: false` = «ikke spam».
    func learn(_ list: [MessageSummary], spam: Bool, rememberSender: Bool) {
        guard !list.isEmpty else { return }
        for m in list {
            learn(tokens: Self.tokens(for: m), id: Self.trainingID(for: m), spam: spam)
            guard rememberSender else { continue }
            let address = MIME.address(from: m.from).lowercased()
            guard address.contains("@") else { continue }
            if spam {
                blockedSenders.insert(address)
                allowedSenders.remove(address)
            } else {
                allowedSenders.insert(address)
                blockedSenders.remove(address)
            }
        }
        if rememberSender { saveSenders() }
        scheduleSave()
    }

    /// Lærer av en åpnet e-post (fra et eget vindu, der lista ikke har den).
    func learn(_ m: MessageBody, spam: Bool) {
        var s = MessageSummary(uid: 0, from: m.from, subject: m.subject, date: m.date, seen: true)
        s.replyTo = m.replyTo
        s.authResults = m.authResults
        s.messageID = m.messageID
        let text = m.plainText ?? m.html.map(HTMLText.strip) ?? ""
        s.snippet = String(text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).prefix(1200))
        learn([s], spam: spam, rememberSender: true)
    }

    private func learn(tokens words: Set<String>, id: String, spam: Bool) {
        if let before = trained[id] {
            if before == spam { return }
            // Ombestemt: trekk fra det som ble lært forrige gang.
            adjust(words, spam: before, by: -1)
        }
        adjust(words, spam: spam, by: 1)
        trained[id] = spam
    }

    private func adjust(_ words: Set<String>, spam: Bool, by delta: Int) {
        if spam { spamCount = max(0, spamCount + delta) } else { hamCount = max(0, hamCount + delta) }
        for w in words {
            let k = Self.key(w)
            var c = tokens[k] ?? Counts(s: 0, h: 0)
            if spam { c.s = max(0, c.s + delta) } else { c.h = max(0, c.h + delta) }
            tokens[k] = (c.s == 0 && c.h == 0) ? nil : c
        }
    }

    func unblock(_ address: String) {
        blockedSenders.remove(address)
        saveSenders()
    }

    /// Glemmer alt filteret har lært (avsenderlistene også).
    func reset() {
        tokens = [:]
        trained = [:]
        spamCount = 0
        hamCount = 0
        bootstrapped = []
        allowedSenders = []
        blockedSenders = []
        saveSenders()
        save()
    }

    // MARK: - Første gang og hva som er sjekket

    func needsBootstrap(_ email: String) -> Bool { !bootstrapped.contains(email.lowercased()) }

    func markBootstrapped(_ email: String) {
        bootstrapped.insert(email.lowercased())
        scheduleSave()
    }

    func watermark(for email: String) -> UInt32? { watermark[email.lowercased()] }

    func setWatermark(_ uid: UInt32, for email: String) {
        guard watermark[email.lowercased()] != uid else { return }
        watermark[email.lowercased()] = uid
        scheduleSave()
    }

    // MARK: - Ord og kjennetegn

    /// Ordene og kjennetegnene filteret ser på. Prefiksene holder f.eks. ord i emnet og i teksten fra hverandre.
    static func tokens(for m: MessageSummary) -> Set<String> {
        var t = Set<String>()
        let address = MIME.address(from: m.from).lowercased()
        let domain = Safety.domain(of: address)
        if address.contains("@") { t.insert("a:" + address) }
        if !domain.isEmpty {
            t.insert("d:" + domain)
            t.insert("o:" + domain.split(separator: ".").suffix(2).joined(separator: "."))
            if let tld = domain.split(separator: ".").last { t.insert("tld:" + tld) }
        }
        for w in words(MIME.displayName(from: m.from)) { t.insert("n:" + w) }
        let subject = m.subject == "(uten emne)" ? "" : m.subject
        for w in words(subject) { t.insert("s:" + w) }
        let text = m.snippet.isEmpty ? m.preview : m.snippet
        for w in words(text).prefix(300) { t.insert("b:" + w) }

        // Kjennetegn som ikke er ord.
        switch Safety.authStatus(m.authResults, fromDomain: domain) {
        case .pass: t.insert("auth:pass")
        case .fail: t.insert("auth:fail")
        case .none: t.insert("auth:none")
        }
        if subject.isEmpty { t.insert("m:noemne") }
        if Safety.looksUrgent(subject) { t.insert("m:haster") }
        let letters = subject.filter(\.isLetter)
        if letters.count >= 8, letters == letters.uppercased() { t.insert("m:storebokstaver") }
        if subject.filter({ $0 == "!" }).count >= 2 { t.insert("m:utrop") }
        if subject.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) { t.insert("m:emoji") }
        let reply = MIME.address(from: m.replyTo).lowercased()
        if reply.contains("@"), !Safety.sameOrganization(Safety.domain(of: reply), domain) { t.insert("m:svarannet") }
        if Safety.emailAddresses(in: MIME.displayName(from: m.from)).contains(where: { $0 != address }) { t.insert("m:navnadresse") }
        if m.serverSaysSpam { t.insert("m:serverspam") }
        if m.isBulk { t.insert("m:nyhetsbrev") }
        if text.isEmpty { t.insert("m:tomtekst") }
        if m.to.isEmpty || m.to.lowercased().contains("undisclosed") { t.insert("m:skjultmottaker") }
        return t
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .compactMap { w -> String? in
                guard w.count >= 2, w.count <= 24 else { return nil }
                if w.allSatisfy(\.isNumber) { return w.count >= 4 ? "#tall" : nil }
                return w
            }
    }

    private static func key(_ token: String) -> String {
        // Samme resultat som før (16 hex-tegn), men uten String(format:), som er tregt.
        var out = [UInt8]()
        out.reserveCapacity(16)
        for b in SHA256.hash(data: Data(token.utf8)).prefix(8) {
            out.append(hexDigits[Int(b >> 4)])
            out.append(hexDigits[Int(b & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    private static func trainingID(for m: MessageSummary) -> String {
        let base = m.messageID.isEmpty ? "\(m.from)|\(m.subject)|\(m.date?.timeIntervalSince1970 ?? 0)" : m.messageID
        return key("id:" + base.lowercased())
    }

    // MARK: - Lagring

    private static var fileURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MailPulse", isDirectory: true) else { return nil }  // intern mappe, beholdt fra MailPulse-tiden
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("spamfilter.json")
    }

    private func load() {
        guard let url = Self.fileURL, let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        tokens = stored.tokens
        trained = stored.trained
        spamCount = stored.spamCount
        hamCount = stored.hamCount
        bootstrapped = Set(stored.bootstrapped)
        watermark = stored.watermark
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    private func save() {
        // Hold fila liten: fjern ord som bare er sett én gang når det blir veldig mange.
        if tokens.count > 60_000 {
            tokens = tokens.filter { $0.value.s + $0.value.h > 1 }
        }
        if trained.count > 20_000 {
            trained = Dictionary(uniqueKeysWithValues: trained.prefix(15_000).map { ($0.key, $0.value) })
        }
        let stored = Stored(spamCount: spamCount, hamCount: hamCount, tokens: tokens, trained: trained,
                            bootstrapped: Array(bootstrapped), watermark: watermark)
        guard let url = Self.fileURL else { return }
        // Gjøres i bakgrunnen (fila kan være stor), én om gangen og i riktig rekkefølge.
        Self.saveQueue.async {
            guard let data = try? JSONEncoder().encode(stored) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    private static let saveQueue = DispatchQueue(label: "SENTIQ.spamfilter.save", qos: .utility)

    private func saveSenders() {
        UserDefaults.standard.set(Array(allowedSenders).sorted(), forKey: "spam.allowed.v1")
        UserDefaults.standard.set(Array(blockedSenders).sorted(), forKey: "spam.blocked.v1")
    }
}

// MARK: - I appen

extension MailStore {
    /// Adressene du har sendt e-post til i en bestemt konto (fra «Sendt»), når de er kjent.
    func knownAddresses(for a: Account) -> Set<String> {
        var set = watcher.knownSenders[a.email.lowercased()] ?? []
        if a.email == account?.email { set.formUnion(knownSenders) }
        return set
    }

    /// Filteret flyttet e-post til søppelpost: vis det, med «Angre».
    func spamWasMoved(_ entries: [SpamLogEntry], in a: Account) {
        guard !entries.isEmpty else { return }
        Insights.bump(.spam, by: entries.count)
        SpamStats.record(entries)
        let filter = SpamFilter.shared
        filter.log.insert(contentsOf: entries, at: 0)
        if filter.log.count > 100 { filter.log.removeLast(filter.log.count - 100) }
        let text = entries.count == 1
            ? "Flyttet «\(entries[0].subject)» fra \(MIME.displayName(from: entries[0].from)) til søppelpost."
            : "Flyttet \(entries.count) e-poster til søppelpost."
        showToast(text, actionLabel: "Angre") { [weak self] in
            Task { await self?.undoSpam(entries) }
        }
        if isShowingInbox(of: a) && !isLoading {
            Task { await refresh() }
        } else if a.email == account?.email, let junk = folder(.junk) {
            unreadCounts[junk.path, default: 0] += entries.count
        }
    }

    /// Flytter e-post som filteret flyttet, tilbake til innboksen, og lærer at det ikke var spam.
    func undoSpam(_ entries: [SpamLogEntry]) async {
        var restored: [SpamLogEntry] = []
        for (email, group) in Dictionary(grouping: entries, by: \.accountEmail) {
            guard let a = self.account(email: email) else { continue }
            await withClient(a) { client in
                for e in group {
                    let uids = try await client.uids(messageID: e.messageID, in: e.junkPath)
                    guard !uids.isEmpty else { continue }
                    let summaries = try await client.fetchSummaries(mailbox: e.junkPath, uids: uids)
                    try await client.move(uids: uids, from: e.junkPath, to: "INBOX")
                    SpamFilter.shared.learn(summaries, spam: false, rememberSender: true)
                    restored.append(e)
                }
            }
        }
        let ids = Set(restored.map(\.id))
        SpamFilter.shared.log.removeAll { ids.contains($0.id) }
        if restored.count < entries.count {
            errorMessage = "Noen av e-postene ble ikke funnet i søppelpost. Se etter dem der og bruk «Ikke spam»."
        }
        if !restored.isEmpty {
            showToast(restored.count == 1 ? "Flyttet tilbake til innboksen." : "Flyttet \(restored.count) e-poster tilbake til innboksen.")
            await refresh()
        }
    }

    /// «Ikke spam»: flytter e-post fra søppelpost til innboksen. Filteret lærer av det (se `move`).
    func notSpam(uids: [UInt32]) async {
        await move(uids: uids, missing: "Fant ikke innboksen.") { self.folder(.inbox, for: $0) }
    }

    func notSpamCurrent() async { await notSpam(uids: actionUIDs) }

    /// Kalles når e-post flyttes: lærer «spam» når den flyttes til søppelpost, og «ikke spam» når den flyttes ut.
    func learnFromMove(_ uids: [UInt32], from source: MailFolder.Kind, to target: MailFolder.Kind) {
        let list = uids.compactMap { message($0) }
        guard !list.isEmpty else { return }
        if target == .junk && source != .junk {
            let safe = list.filter {
                let a = MIME.address(from: $0.from).lowercased()
                return !trustedSenders.contains(a) && !knownSenders.contains(a)
            }
            SpamFilter.shared.learn(list, spam: true, rememberSender: false)
            SpamFilter.shared.learn(safe, spam: true, rememberSender: true)
        } else if source == .junk && target != .junk && target != .trash {
            SpamFilter.shared.learn(list, spam: false, rememberSender: true)
        }
    }

    /// Sjekker innboksene til alle kontoene nå (Innstillinger → Spam).
    func checkInboxesForSpam() async {
        var total = 0
        for a in accounts {
            total += await watcher.sweep(a, lastCount: 200)
        }
        if total == 0 { showToast("Fant ingen spam i innboksene.") }
    }
}
