import Foundation
import CryptoKit

/// Et svar fra IMAP-serveren. `literals` er rådata (f.eks. selve e-posten) som fulgte med.
struct IMAPResponse {
    var text: String
    var literals: [Data]
}

/// Minimal IMAP-klient (RFC 3501). Kun port 993 med TLS er tillatt.
actor IMAPClient {
    private let conn: SecureConnection
    private var tagCounter = 0
    /// Gmail har egne utvidelser (X-GM-THRID) som gir samtale-ID direkte.
    let isGmail: Bool
    /// Forbindelser fra `connect` legges tilbake i bassenget (IMAPPool) ved `logout`, så neste
    /// handling slipper ny TLS-oppkobling og innlogging. nil = egen forbindelse som kobles fra.
    private let poolKey: String?
    /// Mappen som er åpen nå, og om den er åpnet skrivebeskyttet (EXAMINE).
    private var selected: (mailbox: String, readOnly: Bool)?
    /// Når forbindelsen sist ble lagt tilbake i bassenget.
    private var idleSince = Date()

    private init(conn: SecureConnection, isGmail: Bool, poolKey: String?) {
        self.conn = conn
        self.isGmail = isGmail
        self.poolKey = poolKey
    }

    /// Gir en innlogget forbindelse: en ledig fra bassenget hvis det finnes en som virker, ellers en ny.
    /// Kall `logout()` når du er ferdig, så kan den brukes om igjen.
    /// `mailbox`: mappen som skal brukes. Har bassenget en forbindelse som allerede står i den mappen,
    /// velges den, så slipper vi en ny SELECT (tregt i store Gmail-mapper som «Alle e-poster»).
    static func connect(account: Account, password: String, mailbox: String? = nil) async throws -> IMAPClient {
        let key = poolKey(account: account, password: password)
        while let client = await IMAPPool.shared.take(key, mailbox: mailbox) {
            if await client.stillAlive() { return client }
            client.forceClose()
        }
        return try await openNew(account: account, password: password, poolKey: key)
    }

    /// En egen forbindelse som ikke deles (brukes til å vente på ny e-post med IDLE).
    static func connectDedicated(account: Account, password: String) async throws -> IMAPClient {
        try await openNew(account: account, password: password, poolKey: nil)
    }

    /// Nøkkelen i bassenget. Passordet er med (som SHA-256), så et nytt passord gir nye forbindelser.
    private static func poolKey(account: Account, password: String) -> String {
        let digest = SHA256.hash(data: Data("\(account.email)|\(account.imapHost)|\(account.username)|\(password)".utf8))
        return account.email.lowercased() + "#" + digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func openNew(account: Account, password: String, poolKey: String?) async throws -> IMAPClient {
        guard account.imapPort == 993 else {
            throw MailError.insecureServer("IMAP må bruke port 993 (kryptert).")
        }
        let conn = SecureConnection(host: account.imapHost, port: account.imapPort)
        conn.startTLS()
        let host = account.imapHost.lowercased()
        let client = IMAPClient(conn: conn, isGmail: host.hasSuffix("gmail.com") || host.hasSuffix("googlemail.com"),
                                poolKey: poolKey)
        try await client.readGreeting()
        if account.usesGoogle {
            // «password» er her refresh token fra Google-innloggingen.
            let token = try await GoogleOAuth.accessToken(refreshToken: password)
            try await client.authenticateXOAUTH2(user: account.email, token: token)
        } else {
            try await client.login(username: account.username, password: password)
        }
        return client
    }

    private func readGreeting() async throws {
        let line = try await conn.readLine(timeout: 30)
        guard line.hasPrefix("* OK") || line.hasPrefix("* PREAUTH") else {
            throw MailError.server(line)
        }
    }

    private func login(username: String, password: String) async throws {
        guard username.allSatisfy({ $0.isASCII }), password.allSatisfy({ $0.isASCII }) else {
            throw MailError.invalidInput("Brukernavn og passord kan bare inneholde vanlige tegn (A–Z, 0–9 osv.). Bruk et app-passord.")
        }
        _ = try await command("LOGIN \(quote(username)) \(quote(password))", redactInErrors: true)
    }

    /// Innlogging med Google (SASL XOAUTH2, med svaret direkte i kommandoen).
    private func authenticateXOAUTH2(user: String, token: String) async throws {
        tagCounter += 1
        let tag = String(format: "A%04d", tagCounter)
        try await conn.write("\(tag) AUTHENTICATE XOAUTH2 \(GoogleOAuth.xoauth2(user: user, token: token))\r\n")
        while true {
            let line = try await conn.readLine()
            if line.hasPrefix("+") {
                // Feil: serveren sender detaljer og venter på en tom linje før den svarer NO.
                try await conn.write("\r\n")
                continue
            }
            if line.hasPrefix(tag + " ") {
                if line.dropFirst(tag.count + 1).uppercased().hasPrefix("OK") { return }
                throw MailError.server("Google godtok ikke innloggingen. Fjern kontoen og logg inn med Google på nytt.")
            }
        }
    }

    /// Ferdig med forbindelsen. Er den fra bassenget og i orden, legges den tilbake dit (forblir innlogget
    /// i noen minutter). Ellers logges det ut.
    func logout() async {
        if let poolKey, !conn.broken {
            idleSince = Date()
            await IMAPPool.shared.put(self, key: poolKey, mailbox: selected?.mailbox)
            return
        }
        await reallyLogout()
    }

    /// Logger ut og lukker forbindelsen.
    func reallyLogout() async {
        if !conn.broken { _ = try? await command("LOGOUT") }
        conn.close()
    }

    /// Lever forbindelsen fortsatt? Brukt før en ledig forbindelse tas i bruk igjen.
    /// NOOP tar også imot meldinger serveren har sendt mens den lå ledig.
    func stillAlive() async -> Bool {
        guard !conn.broken else { return false }
        // Nylig brukt: hopp over NOOP (sparer en rundtur per klikk). Etter dvale er det alltid lenger enn dette.
        if Date().timeIntervalSince(idleSince) < 30 { return true }
        do {
            _ = try await command("NOOP", timeout: 8)
            return !conn.broken
        } catch {
            return false
        }
    }

    nonisolated var isBroken: Bool { conn.broken }

    /// Velger innboksen og returnerer antall meldinger.
    func selectInbox() async throws -> Int {
        try await select("INBOX", readOnly: false)
    }

    /// Velger en mappe. `readOnly` (EXAMINE) endrer ingenting på serveren.
    func select(_ mailbox: String, readOnly: Bool) async throws -> Int {
        selected = nil
        let responses = try await command("\(readOnly ? "EXAMINE" : "SELECT") \(quote(mailbox))")
        selected = (mailbox, readOnly)
        // Den siste EXISTS gjelder (en gjenbrukt forbindelse kan ha eldre beskjeder først).
        var exists = 0
        lastUIDValidity = nil
        for r in responses {
            if let range = r.text.range(of: "[UIDVALIDITY ", options: .caseInsensitive) {
                lastUIDValidity = UInt32(r.text[range.upperBound...].prefix { $0.isNumber })
            }
            let parts = r.text.split(separator: " ")
            if parts.count >= 3, parts[0] == "*", parts[2].uppercased() == "EXISTS", let n = Int(parts[1]) {
                exists = n
            }
        }
        return exists
    }

    /// Sørger for at mappen er åpen. Hopper over SELECT hvis den allerede er åpen
    /// (en mappe åpnet for skriving kan også leses).
    private func ensureSelected(_ mailbox: String, readOnly: Bool) async throws {
        if let s = selected, s.mailbox == mailbox, readOnly || !s.readOnly { return }
        _ = try await select(mailbox, readOnly: readOnly)
    }

    /// Henter avsender/emne/dato for de nyeste `count` meldingene i en mappe.
    ///
    /// `known`: lista vi har fra før i denne mappen. Da hentes bare flaggene (lest, stjerne …) for alle,
    /// og hele oversikten bare for e-post som er ny. Det er mye mindre data enn å hente alt på nytt.
    /// Mappen åpnes for skriving (SELECT), så det ikke trengs en ny SELECT når en e-post åpnes etterpå.
    func fetchRecent(mailbox: String = "INBOX", count: Int, known: [MessageSummary] = []) async throws -> [MessageSummary] {
        let exists = try await select(mailbox, readOnly: false)
        guard exists > 0 else { return [] }
        let start = max(1, exists - count + 1)
        let validityKey = "\(poolKey ?? "")|\(mailbox)"
        let sameValidity = Self.validityStore.swap(validityKey, lastUIDValidity)
        guard !known.isEmpty, sameValidity else {
            let responses = try await command("FETCH \(start):\(exists) \(summaryItems)")
            return Self.parseSummaries(responses)
        }
        var flags: [UInt32: (seen: Bool, flagged: Bool, answered: Bool)] = [:]
        for r in try await command("FETCH \(start):\(exists) (UID FLAGS)") where r.text.contains(" FETCH (") {
            guard let uid = Self.number(after: "UID ", in: r.text) else { continue }
            flags[uid] = (r.text.range(of: "\\Seen", options: .caseInsensitive) != nil,
                          r.text.range(of: "\\Flagged", options: .caseInsensitive) != nil,
                          r.text.range(of: "\\Answered", options: .caseInsensitive) != nil)
        }
        let byUID = Dictionary(known.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
        let missing = flags.keys.filter { byUID[$0] == nil }
        var result: [MessageSummary] = []
        for chunk in Self.chunks(missing.sorted()) {
            result += Self.parseSummaries(try await command("UID FETCH \(chunk) \(summaryItems)"))
        }
        for (uid, f) in flags {
            guard var m = byUID[uid] else { continue }
            m.seen = f.seen
            m.flagged = f.flagged
            m.answered = f.answered
            result.append(m)
        }
        return result.sorted { $0.uid > $1.uid }
    }

    /// UIDVALIDITY fra siste SELECT/EXAMINE. Endres den, betyr de gamle UID-ene noe annet.
    private var lastUIDValidity: UInt32?

    /// Husker UIDVALIDITY per konto og mappe på tvers av forbindelser.
    private static let validityStore = ValidityStore()

    final class ValidityStore: @unchecked Sendable {
        private var values: [String: UInt32] = [:]
        private let lock = NSLock()
        /// Lagrer ny verdi og sier om den var lik den forrige.
        func swap(_ key: String, _ value: UInt32?) -> Bool {
            lock.lock(); defer { lock.unlock() }
            let old = values[key]
            values[key] = value
            return value != nil && old == value
        }
    }

    /// Henter oversikten (avsender, emne, dato …) for bestemte e-poster, f.eks. treff fra et søk.
    func fetchSummaries(mailbox: String, uids: [UInt32]) async throws -> [MessageSummary] {
        guard !uids.isEmpty else { return [] }
        try await ensureSelected(mailbox, readOnly: true)
        var result: [MessageSummary] = []
        for chunk in Self.chunks(uids) {
            result += Self.parseSummaries(try await command("UID FETCH \(chunk) \(summaryItems)"))
        }
        return result.sorted { $0.uid > $1.uid }
    }

    private var summaryItems: String {
        "(UID FLAGS RFC822.SIZE\(isGmail ? " X-GM-THRID" : "") BODY.PEEK[HEADER.FIELDS (FROM TO SUBJECT DATE REPLY-TO AUTHENTICATION-RESULTS CONTENT-TYPE CONTENT-TRANSFER-ENCODING MESSAGE-ID IN-REPLY-TO REFERENCES X-SPAM-FLAG X-SPAM-STATUS LIST-UNSUBSCRIBE PRECEDENCE)] BODY.PEEK[TEXT]<0.3000>)"
    }

    /// Alle e-poster i mappen som hører til samme Gmail-samtale.
    func searchGmailThread(_ threadID: UInt64, in mailbox: String) async throws -> [UInt32] {
        guard isGmail else { return [] }
        try await ensureSelected(mailbox, readOnly: true)
        let responses = try await command("UID SEARCH X-GM-THRID \(threadID)")
        var uids: [UInt32] = []
        for r in responses where r.text.uppercased().hasPrefix("* SEARCH") {
            for part in r.text.dropFirst(8).split(separator: " ") {
                if let n = UInt32(part) { uids.append(n) }
            }
        }
        return uids
    }

    private static func parseSummaries(_ responses: [IMAPResponse]) -> [MessageSummary] {
        var result: [MessageSummary] = []
        for r in responses where r.text.contains(" FETCH (") && !r.literals.isEmpty {
            guard let uid = Self.number(after: "UID ", in: r.text) else { continue }
            let size = Int(Self.number(after: "RFC822.SIZE ", in: r.text.uppercased()) ?? 0)
            let seen = r.text.range(of: "\\Seen", options: .caseInsensitive) != nil
            let flagged = r.text.range(of: "\\Flagged", options: .caseInsensitive) != nil
            let answered = r.text.range(of: "\\Answered", options: .caseInsensitive) != nil
            // Hvilken literal er hodet og hvilken er teksten? Rekkefølgen følger svaret fra serveren.
            let upper = r.text.uppercased()
            let headerPos = upper.range(of: "BODY[HEADER")?.lowerBound
            let textPos = upper.range(of: "BODY[TEXT]")?.lowerBound
            var headerData = r.literals.first ?? Data()
            var textData = Data()
            if r.literals.count >= 2, let h = headerPos, let t = textPos {
                headerData = h < t ? r.literals[0] : r.literals[1]
                textData = h < t ? r.literals[1] : r.literals[0]
            }
            let headers = MIME.parseHeaders(headerData)
            let from = MIME.decodeEncodedWords(MIME.header("from", in: headers) ?? "")
            let subject = MIME.decodeEncodedWords(MIME.header("subject", in: headers) ?? "")
            let date = MIME.parseDate(MIME.header("date", in: headers) ?? "")
            let snippet = textData.isEmpty ? "" : MIME.preview(
                contentType: MIME.header("content-type", in: headers) ?? "",
                transferEncoding: MIME.header("content-transfer-encoding", in: headers) ?? "",
                start: textData, maxLength: 1200)
            let preview = String(snippet.prefix(500))
            let spamFlag = (MIME.header("x-spam-flag", in: headers) ?? "").lowercased().contains("yes")
                || (MIME.header("x-spam-status", in: headers) ?? "").lowercased().hasPrefix("yes")
            let bulk = MIME.header("list-unsubscribe", in: headers) != nil
                || ["bulk", "list"].contains((MIME.header("precedence", in: headers) ?? "").lowercased().trimmingCharacters(in: .whitespaces))
            var thread: UInt64?
            if let found = r.text.range(of: "X-GM-THRID ", options: .caseInsensitive) {
                thread = UInt64(r.text[found.upperBound...].prefix { $0.isNumber })
            }
            result.append(MessageSummary(uid: uid,
                                         from: from.isEmpty ? "(ukjent avsender)" : from,
                                         subject: subject.isEmpty ? "(uten emne)" : subject,
                                         date: date, seen: seen, flagged: flagged, answered: answered,
                                         replyTo: MIME.decodeEncodedWords(MIME.header("reply-to", in: headers) ?? ""),
                                         authResults: MIME.header("authentication-results", in: headers) ?? "",
                                         to: MIME.decodeEncodedWords(MIME.header("to", in: headers) ?? ""),
                                         preview: preview,
                                         snippet: snippet,
                                         serverSaysSpam: spamFlag,
                                         isBulk: bulk,
                                         messageID: MIME.header("message-id", in: headers) ?? "",
                                         inReplyTo: MIME.header("in-reply-to", in: headers) ?? "",
                                         references: MIME.header("references", in: headers) ?? "",
                                         gmThreadID: thread,
                                         size: size))
        }
        return result.sorted { $0.uid > $1.uid }
    }

    /// Lager en ny mappe. Navnet må allerede være kodet (MailFolder.encodeModifiedUTF7).
    func createFolder(_ path: String) async throws {
        try await command("CREATE \(quote(path))")
    }

    /// Gir en mappe nytt navn (begge navn kodet som modified UTF-7).
    func renameFolder(_ path: String, to newPath: String) async throws {
        selected = nil
        try await command("RENAME \(quote(path)) \(quote(newPath))")
    }

    /// Sletter en mappe på serveren.
    func deleteFolder(_ path: String) async throws {
        selected = nil
        try await command("DELETE \(quote(path))")
    }

    /// Henter hele meldingen. Meldingen markeres samtidig som lest.
    func fetchMessage(uid: UInt32, mailbox: String = "INBOX") async throws -> MessageBody {
        try await ensureSelected(mailbox, readOnly: false)
        let responses = try await command("UID FETCH \(uid) (BODY[])")
        guard let raw = responses.first(where: { $0.text.contains(" FETCH (") && !$0.literals.isEmpty })?.literals.first else {
            throw MailError.server("Fant ikke meldingen.")
        }
        return MIME.parseMessage(raw)
    }

    /// Antall uleste i mange mapper på én gang. Alle STATUS-kommandoene sendes samlet, og svarene leses
    /// etterpå, så det tar omtrent like lang tid som én mappe. Mapper som feiler, er ikke med.
    func unseenCounts(_ mailboxes: [String]) async throws -> [String: Int] {
        guard !mailboxes.isEmpty else { return [:] }
        var tags: [String] = []
        var batch = ""
        for m in mailboxes {
            let cmd = "STATUS \(quote(m)) (UNSEEN)"
            guard !cmd.contains("\r"), !cmd.contains("\n") else { throw MailError.invalidInput("Ugyldige tegn i mappenavn.") }
            tagCounter += 1
            let tag = String(format: "A%04d", tagCounter)
            tags.append(tag)
            batch += "\(tag) \(cmd)\r\n"
        }
        try await conn.write(batch)
        // Serveren svarer i samme rekkefølge: «* STATUS …» før den tilhørende «A00x OK».
        var result: [String: Int] = [:]
        var remaining = Dictionary(uniqueKeysWithValues: tags.enumerated().map { ($1, $0) })
        var pendingCount: Int?
        while !remaining.isEmpty {
            let r = try await readResponse()
            let upper = r.text.uppercased()
            if upper.hasPrefix("* STATUS") {
                if let n = Self.number(after: "UNSEEN ", in: upper) { pendingCount = Int(n) }
                continue
            }
            guard let space = r.text.firstIndex(of: " "),
                  let i = remaining.removeValue(forKey: String(r.text[..<space])) else { continue }
            if r.text[r.text.index(after: space)...].uppercased().hasPrefix("OK"), let n = pendingCount {
                result[mailboxes[i]] = n
            }
            pendingCount = nil
        }
        return result
    }

    /// Antall uleste meldinger i en mappe (uten å åpne den).
    func unseenCount(_ mailbox: String) async throws -> Int {
        let responses = try await command("STATUS \(quote(mailbox)) (UNSEEN)")
        for r in responses where r.text.uppercased().contains("UNSEEN") {
            if let n = Self.number(after: "UNSEEN ", in: r.text.uppercased()) { return Int(n) }
        }
        return 0
    }

    // MARK: - Ny e-post i sanntid (IDLE), utkast (APPEND)

    /// Kan serveren varsle om ny e-post med en gang (IDLE, RFC 2177)?
    func supportsIdle() async -> Bool {
        guard let responses = try? await command("CAPABILITY") else { return false }
        return responses.contains { $0.text.uppercased().contains(" IDLE") }
    }

    /// Åpner mappen uten å endre noe, og returnerer UID-en neste nye e-post vil få.
    func uidNext(_ mailbox: String) async throws -> UInt32 {
        selected = nil
        let responses = try await command("EXAMINE \(quote(mailbox))")
        selected = (mailbox, true)
        for r in responses {
            if let n = Self.number(after: "[UIDNEXT ", in: r.text.uppercased()) { return n }
        }
        // Noen servere sender ikke UIDNEXT: bruk høyeste UID + 1.
        let found = try await command("UID SEARCH ALL")
        var highest: UInt32 = 0
        for r in found where r.text.uppercased().hasPrefix("* SEARCH") {
            for part in r.text.dropFirst(8).split(separator: " ") {
                if let n = UInt32(part) { highest = max(highest, n) }
            }
        }
        return highest + 1
    }

    /// Venter til serveren melder om ny e-post i mappen som er åpen, eller til tiden er ute.
    /// Returnerer true hvis det kom noe nytt. Ved tidsavbrudd kastes en feil, og forbindelsen bør kobles opp på nytt.
    func idle(seconds: TimeInterval) async throws -> Bool {
        tagCounter += 1
        let tag = String(format: "A%04d", tagCounter)
        try await conn.write("\(tag) IDLE\r\n")
        while true {
            let line = try await conn.readLine(timeout: 30)
            if line.hasPrefix("+") { break }
            if line.hasPrefix(tag + " ") { throw MailError.server(String(line.dropFirst(tag.count + 1))) }
        }
        let deadline = Date().addingTimeInterval(seconds)
        var changed = false
        while !changed {
            let remaining = deadline.timeIntervalSinceNow
            if remaining < 1 { break }
            let line = try await conn.readLine(timeout: remaining).uppercased()
            if line.hasPrefix("* ") && (line.hasSuffix(" EXISTS") || line.hasSuffix(" RECENT")) { changed = true }
        }
        try await conn.write("DONE\r\n")
        while true {
            let r = try await readResponse()
            if r.text.hasPrefix(tag + " ") { break }
        }
        return changed
    }

    /// Avbryter forbindelsen med en gang (brukes når en konto fjernes mens den venter på ny e-post).
    nonisolated func forceClose() {
        conn.close()
    }

    /// Legger en hel e-post inn i en mappe (f.eks. «Utkast»). Returnerer UID-en hvis serveren oppgir den.
    @discardableResult
    func append(_ mailbox: String, message: Data, flags: String) async throws -> UInt32? {
        tagCounter += 1
        let tag = String(format: "A%04d", tagCounter)
        try await conn.write("\(tag) APPEND \(quote(mailbox)) (\(flags)) {\(message.count)}\r\n")
        while true {
            let line = try await conn.readLine()
            if line.hasPrefix("+") { break }
            if line.hasPrefix(tag + " ") { throw MailError.server(String(line.dropFirst(tag.count + 1))) }
        }
        try await conn.write(message, timeout: 600)
        try await conn.write("\r\n")
        while true {
            let r = try await readResponse()
            guard r.text.hasPrefix(tag + " ") else { continue }
            let status = r.text.dropFirst(tag.count + 1)
            guard status.uppercased().hasPrefix("OK") else { throw MailError.server(String(status)) }
            // «OK [APPENDUID 1234 56] …»
            if let range = status.range(of: "[APPENDUID ", options: .caseInsensitive) {
                let parts = status[range.upperBound...].split(separator: " ")
                if parts.count >= 2 { return UInt32(parts[1].prefix { $0.isNumber }) }
            }
            return nil
        }
    }

    /// Henter hele e-posten slik den ligger på serveren, uten å merke den som lest.
    func fetchRaw(uid: UInt32, mailbox: String) async throws -> Data {
        try await ensureSelected(mailbox, readOnly: true)
        let responses = try await command("UID FETCH \(uid) (BODY.PEEK[])")
        guard let raw = responses.first(where: { $0.text.contains(" FETCH (") && !$0.literals.isEmpty })?.literals.first else {
            throw MailError.server("Fant ikke meldingen.")
        }
        return raw
    }

    /// Henter og tolker en e-post på forhånd uten å merke den som lest (så den vises med en gang når
    /// du klikker på den). Kryptert e-post hoppes over, så nøkkelringen ikke spør om noe du ikke har bedt om.
    func prefetchMessage(uid: UInt32, mailbox: String) async throws -> MessageBody? {
        let raw = try await fetchRaw(uid: uid, mailbox: mailbox)
        let head = MIME.latin1(raw.prefix(16 * 1024)).lowercased()
        if head.contains("pkcs7-mime") || head.contains("multipart/encrypted") { return nil }
        return MIME.parseMessage(raw)
    }

    /// UID-ene til e-post med en bestemt Message-ID i mappen.
    func uids(messageID: String, in mailbox: String) async throws -> [UInt32] {
        guard !messageID.isEmpty else { return [] }
        return try await searchUIDs(mailbox, terms: [SearchTerm(key: "HEADER MESSAGE-ID", value: messageID)])
    }

    // MARK: - Mapper

    /// Alle mapper på kontoen. Spesialmappene (RFC 6154) kjennes igjen uansett hva de heter på ditt språk.
    func listFolders() async throws -> [MailFolder] {
        let responses = try await command("LIST \"\" \"*\"")
        var folders: [MailFolder] = []
        for r in responses where r.text.uppercased().hasPrefix("* LIST (") {
            guard let close = r.text.firstIndex(of: ")"),
                  let path = Self.mailboxName(fromListLine: r.text, literals: r.literals) else { continue }
            let attrs = r.text[..<close].lowercased()
            if attrs.contains("\\noselect") || attrs.contains("\\nonexistent") { continue }
            let kind: MailFolder.Kind
            if path.uppercased() == "INBOX" { kind = .inbox }
            else if attrs.contains("\\drafts") { kind = .drafts }
            else if attrs.contains("\\sent") { kind = .sent }
            else if attrs.contains("\\flagged") { kind = .flagged }
            else if attrs.contains("\\all") || attrs.contains("\\archive") { kind = .archive }
            else if attrs.contains("\\junk") { kind = .junk }
            else if attrs.contains("\\trash") { kind = .trash }
            else if attrs.contains("\\important") { continue }   // Gmails «Viktig» – dobbelt opp med innboksen
            else { kind = .other }
            if folders.contains(where: { $0.path == path }) { continue }
            folders.append(MailFolder(path: path, kind: kind))
        }
        return folders.sorted {
            $0.kind.rawValue != $1.kind.rawValue
                ? $0.kind.rawValue < $1.kind.rawValue
                : $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    /// Adressene du har sendt e-post til (fra de siste `limit` sendte meldingene).
    /// Brukes til å kjenne igjen avsendere. Holdes bare i minnet.
    func sentRecipients(sentFolder: String, limit: Int) async throws -> Set<String> {
        var result = Set<String>()
        for block in try await sentHeaders(sentFolder: sentFolder, limit: limit) {
            result.formUnion(Safety.emailAddresses(in: block.header))
        }
        return result
    }

    /// Til- og Kopi-feltene (med navn) og datoen for de siste e-postene i Sendt. Brukes av adresseboka.
    func sentHeaders(sentFolder: String, limit: Int) async throws -> [(header: String, date: Date?)] {
        let exists = try await select(sentFolder, readOnly: true)
        guard exists > 0 else { return [] }
        let start = max(1, exists - limit + 1)
        let responses = try await command("FETCH \(start):\(exists) (BODY.PEEK[HEADER.FIELDS (TO CC DATE)])")
        var result: [(String, Date?)] = []
        for r in responses {
            for literal in r.literals {
                let h = MIME.parseHeaders(literal)
                let to = [MIME.header("to", in: h), MIME.header("cc", in: h)].compactMap { $0 }
                    .map(MIME.decodeEncodedWords).joined(separator: ", ")
                result.append((to, MIME.parseDate(MIME.header("date", in: h) ?? "")))
            }
        }
        return result
    }

    /// Av disse e-postene: de som har vedlegg (ser på BODYSTRUCTURE, uten å laste ned innholdet).
    func withAttachments(_ uids: [UInt32], in mailbox: String) async throws -> [UInt32] {
        guard !uids.isEmpty else { return [] }
        try await ensureSelected(mailbox, readOnly: true)
        var out: [UInt32] = []
        for chunk in Self.chunks(uids) {
            for r in try await command("UID FETCH \(chunk) (UID BODYSTRUCTURE)") where r.text.contains(" FETCH (") {
                guard let uid = Self.number(after: "UID ", in: r.text) else { continue }
                let s = (r.text + r.literals.map { MIME.latin1($0) }.joined()).uppercased()
                if s.contains("\"ATTACHMENT\"") || s.contains("(\"FILENAME\"") || s.contains("\"APPLICATION\" \"PDF\"") {
                    out.append(uid)
                }
            }
        }
        return out
    }

    /// Flytter en melding fra én mappe til en annen.
    func move(uid: UInt32, from source: String, to folder: String) async throws {
        try await ensureSelected(source, readOnly: false)
        do {
            try await command("UID MOVE \(uid) \(quote(folder))")
        } catch {
            // Eldre servere uten MOVE: kopier, merk som slettet, og fjern bare denne meldingen.
            try await command("UID COPY \(uid) \(quote(folder))")
            try await command("UID STORE \(uid) +FLAGS.SILENT (\\Deleted)")
            _ = try? await command("UID EXPUNGE \(uid)")
        }
    }

    // MARK: - Handlinger på mange e-poster (brukes av AI-assistenten)

    /// Ett søkekriterium, f.eks. `UNSEEN` eller `FROM "ola"`. Verdien sendes alltid som literal,
    /// så æøå og spesialtegn virker og ingenting kan tolkes som en IMAP-kommando.
    struct SearchTerm {
        let key: String
        var value: String? = nil
    }

    /// Finner UID-ene til e-postene i mappen som passer med alle kriteriene.
    func searchUIDs(_ mailbox: String, terms: [SearchTerm]) async throws -> [UInt32] {
        try await ensureSelected(mailbox, readOnly: true)
        let responses = try await searchCommand(terms.isEmpty ? [SearchTerm(key: "ALL")] : terms)
        var uids: [UInt32] = []
        for r in responses where r.text.uppercased().hasPrefix("* SEARCH") {
            for part in r.text.dropFirst(8).split(separator: " ") {
                if let n = UInt32(part) { uids.append(n) }
            }
        }
        return uids
    }

    /// Legger til eller fjerner et flagg (f.eks. `\\Seen`) på mange e-poster.
    func setFlag(_ flag: String, on: Bool, uids: [UInt32], in mailbox: String) async throws {
        guard !uids.isEmpty else { return }
        try await ensureSelected(mailbox, readOnly: false)
        for chunk in Self.chunks(uids) {
            try await command("UID STORE \(chunk) \(on ? "+" : "-")FLAGS.SILENT (\(flag))")
        }
    }

    /// Flytter mange e-poster til en annen mappe.
    func move(uids: [UInt32], from source: String, to folder: String) async throws {
        guard !uids.isEmpty else { return }
        try await ensureSelected(source, readOnly: false)
        for chunk in Self.chunks(uids) {
            do {
                try await command("UID MOVE \(chunk) \(quote(folder))")
            } catch {
                try await command("UID COPY \(chunk) \(quote(folder))")
                try await command("UID STORE \(chunk) +FLAGS.SILENT (\\Deleted)")
                _ = try? await command("UID EXPUNGE \(chunk)")
            }
        }
    }

    /// Sletter mange e-poster for godt (brukes bare i mappen «Slettede elementer»).
    func expunge(uids: [UInt32], in mailbox: String) async throws {
        guard !uids.isEmpty else { return }
        try await ensureSelected(mailbox, readOnly: false)
        for chunk in Self.chunks(uids) {
            try await command("UID STORE \(chunk) +FLAGS.SILENT (\\Deleted)")
            _ = try? await command("UID EXPUNGE \(chunk)")
        }
    }

    private static func chunks(_ uids: [UInt32]) -> [String] {
        stride(from: 0, to: uids.count, by: 300).map { start in
            uids[start..<min(start + 300, uids.count)].map(String.init).joined(separator: ",")
        }
    }

    /// `UID SEARCH CHARSET UTF-8 ...` der søkeordene sendes som literals ({n} + bytes).
    private func searchCommand(_ terms: [SearchTerm]) async throws -> [IMAPResponse] {
        let allowedKeys: Set<String> = ["ALL", "SEEN", "UNSEEN", "FLAGGED", "UNFLAGGED", "FROM", "TO",
                                         "SUBJECT", "TEXT", "BEFORE", "SINCE", "OR",
                                         "HEADER MESSAGE-ID", "HEADER REFERENCES", "HEADER IN-REPLY-TO"]
        // Alt sjekkes før noe sendes, så forbindelsen aldri blir stående midt i en kommando.
        for term in terms {
            guard allowedKeys.contains(term.key) else { throw MailError.invalidInput("Ukjent søk.") }
            if term.key == "BEFORE" || term.key == "SINCE",
               let value = term.value, !value.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) {
                throw MailError.invalidInput("Ugyldig dato.")
            }
        }
        tagCounter += 1
        let tag = String(format: "A%04d", tagCounter)
        var pending = "\(tag) UID SEARCH CHARSET UTF-8"
        for term in terms {
            pending += " \(term.key)"
            guard let value = term.value else { continue }
            if term.key == "BEFORE" || term.key == "SINCE" {
                pending += " \(value)"
                continue
            }
            let bytes = Data(value.utf8)
            try await conn.write(pending + " {\(bytes.count)}\r\n")
            pending = ""
            // Vent på «+ klar» fra serveren før søkeordet sendes.
            while true {
                let line = try await conn.readLine()
                if line.hasPrefix("+") { break }
                if line.hasPrefix(tag + " ") { throw MailError.server(String(line.dropFirst(tag.count + 1))) }
            }
            try await conn.write(bytes)
        }
        try await conn.write(pending + "\r\n")

        var responses: [IMAPResponse] = []
        while true {
            let response = try await readResponse()
            if response.text.hasPrefix(tag + " ") {
                let status = response.text.dropFirst(tag.count + 1)
                if status.uppercased().hasPrefix("OK") { return responses }
                throw MailError.server(String(status))
            }
            responses.append(response)
        }
    }

    /// Henter mappenavnet fra en LIST-linje: `* LIST (\\HasNoChildren \\Sent) "/" "[Gmail]/Sent Mail"`.
    static func mailboxName(fromListLine text: String, literals: [Data]) -> String? {
        if let literal = literals.last { return String(decoding: literal, as: UTF8.self) }
        let line = text.trimmingCharacters(in: .whitespaces)
        guard line.hasSuffix("\"") else {
            return line.split(separator: " ").last.map(String.init)
        }
        var chars = Array(line.dropLast())
        var name: [Character] = []
        while let c = chars.popLast() {
            if c == "\"" {
                if chars.last == "\\" {
                    chars.removeLast()
                    name.append(c)
                    continue
                }
                return String(name.reversed())
            }
            name.append(c)
        }
        return nil
    }

    // MARK: - Protokoll

    private func quote(_ s: String) -> String {
        let escaped = s.replacingOccurrences(of: "\\", with: "\\\\")
                       .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    @discardableResult
    private func command(_ cmd: String, redactInErrors: Bool = false, timeout: TimeInterval = 60) async throws -> [IMAPResponse] {
        guard !cmd.contains("\r"), !cmd.contains("\n") else {
            throw MailError.invalidInput("Ugyldige tegn i kommando.")
        }
        tagCounter += 1
        let tag = String(format: "A%04d", tagCounter)
        try await conn.write("\(tag) \(cmd)\r\n")

        var responses: [IMAPResponse] = []
        while true {
            let response = try await readResponse(timeout: timeout)
            if response.text.hasPrefix(tag + " ") {
                let status = response.text.dropFirst(tag.count + 1)
                if status.uppercased().hasPrefix("OK") {
                    return responses
                }
                // Serverens begrunnelse (f.eks. "[AUTHENTICATIONFAILED] Invalid credentials") inneholder aldri passordet.
                let reason = status.drop { $0 != " " }.trimmingCharacters(in: .whitespaces)
                let msg = redactInErrors
                    ? "Innlogging avvist (\(reason)). Sjekk e-postadressen, og at du bruker et app-passord. For Gmail er det 16 bokstaver fra myaccount.google.com/apppasswords."
                    : String(status)
                throw MailError.server(msg)
            }
            responses.append(response)
        }
    }

    /// Leser ett komplett svar, inkludert eventuelle {n}-literals.
    private func readResponse(timeout: TimeInterval = 60) async throws -> IMAPResponse {
        var text = ""
        var literals: [Data] = []
        var line = try await conn.readLine(timeout: timeout)
        while true {
            text += line
            guard let size = Self.literalSize(line) else { break }
            literals.append(try await conn.readBytes(size))
            line = try await conn.readLine(timeout: timeout)
        }
        return IMAPResponse(text: text, literals: literals)
    }

    private static func literalSize(_ line: String) -> Int? {
        guard line.hasSuffix("}"), let open = line.lastIndex(of: "{") else { return nil }
        let inner = line[line.index(after: open)..<line.index(before: line.endIndex)]
        return Int(inner)
    }

    private static func number(after key: String, in text: String) -> UInt32? {
        guard let r = text.range(of: key) else { return nil }
        let digits = text[r.upperBound...].prefix { $0.isNumber }
        return UInt32(digits)
    }
}
