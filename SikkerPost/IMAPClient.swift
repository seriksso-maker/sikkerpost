import Foundation

/// Et svar fra IMAP-serveren. `literals` er rådata (f.eks. selve e-posten) som fulgte med.
struct IMAPResponse {
    var text: String
    var literals: [Data]
}

/// Minimal IMAP-klient (RFC 3501). Kun port 993 med TLS er tillatt.
actor IMAPClient {
    private let conn: SecureConnection
    private var tagCounter = 0

    private init(conn: SecureConnection) {
        self.conn = conn
    }

    static func connect(account: Account, password: String) async throws -> IMAPClient {
        guard account.imapPort == 993 else {
            throw MailError.insecureServer("IMAP må bruke port 993 (kryptert).")
        }
        let conn = SecureConnection(host: account.imapHost, port: account.imapPort)
        conn.startTLS()
        let client = IMAPClient(conn: conn)
        try await client.readGreeting()
        try await client.login(username: account.username, password: password)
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

    func logout() async {
        _ = try? await command("LOGOUT")
        conn.close()
    }

    /// Velger innboksen og returnerer antall meldinger.
    func selectInbox() async throws -> Int {
        let responses = try await command("SELECT INBOX")
        for r in responses {
            let parts = r.text.split(separator: " ")
            if parts.count >= 3, parts[0] == "*", parts[2].uppercased() == "EXISTS", let n = Int(parts[1]) {
                return n
            }
        }
        return 0
    }

    /// Henter avsender/emne/dato for de nyeste `count` meldingene.
    func fetchRecent(count: Int) async throws -> [MessageSummary] {
        let exists = try await selectInbox()
        guard exists > 0 else { return [] }
        let start = max(1, exists - count + 1)
        let responses = try await command(
            "FETCH \(start):\(exists) (UID FLAGS BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)])")

        var result: [MessageSummary] = []
        for r in responses where r.text.contains(" FETCH (") {
            guard let uid = Self.number(after: "UID ", in: r.text) else { continue }
            let seen = r.text.range(of: "\\Seen", options: .caseInsensitive) != nil
            let headers = MIME.parseHeaders(r.literals.first ?? Data())
            let from = MIME.decodeEncodedWords(MIME.header("from", in: headers) ?? "")
            let subject = MIME.decodeEncodedWords(MIME.header("subject", in: headers) ?? "")
            let date = MIME.parseDate(MIME.header("date", in: headers) ?? "")
            result.append(MessageSummary(uid: uid,
                                         from: from.isEmpty ? "(ukjent avsender)" : from,
                                         subject: subject.isEmpty ? "(uten emne)" : subject,
                                         date: date, seen: seen))
        }
        return result.sorted { $0.uid > $1.uid }
    }

    /// Henter hele meldingen. Meldingen markeres samtidig som lest.
    func fetchMessage(uid: UInt32) async throws -> MessageBody {
        _ = try await selectInbox()
        let responses = try await command("UID FETCH \(uid) (BODY[])")
        guard let raw = responses.first(where: { $0.text.contains(" FETCH (") })?.literals.first else {
            throw MailError.server("Fant ikke meldingen.")
        }
        return MIME.parseMessage(raw)
    }

    // MARK: - Protokoll

    private func quote(_ s: String) -> String {
        let escaped = s.replacingOccurrences(of: "\\", with: "\\\\")
                       .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    @discardableResult
    private func command(_ cmd: String, redactInErrors: Bool = false) async throws -> [IMAPResponse] {
        guard !cmd.contains("\r"), !cmd.contains("\n") else {
            throw MailError.invalidInput("Ugyldige tegn i kommando.")
        }
        tagCounter += 1
        let tag = String(format: "A%04d", tagCounter)
        try await conn.write("\(tag) \(cmd)\r\n")

        var responses: [IMAPResponse] = []
        while true {
            let response = try await readResponse()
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
    private func readResponse() async throws -> IMAPResponse {
        var text = ""
        var literals: [Data] = []
        var line = try await conn.readLine()
        while true {
            text += line
            guard let size = Self.literalSize(line) else { break }
            literals.append(try await conn.readBytes(size))
            line = try await conn.readLine()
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
