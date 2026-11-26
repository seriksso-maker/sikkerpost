import Foundation

struct OutgoingMessage {
    var to: [String]
    var cc: [String]
    var subject: String
    var body: String
    var inReplyTo: String?
}

/// Minimal SMTP-klient (RFC 5321). Sender aldri passord eller e-post ukryptert:
/// port 465 bruker TLS fra start, port 587 krever STARTTLS ellers avbrytes sendingen.
enum SMTPClient {

    static func send(_ message: OutgoingMessage, account: Account, password: String) async throws {
        let recipients = message.to + message.cc
        guard !recipients.isEmpty else { throw MailError.invalidInput("Legg inn minst én mottaker.") }
        for addr in recipients + [account.email] where !isSafeAddress(addr) {
            throw MailError.invalidInput("Ugyldig e-postadresse: \(addr)")
        }
        guard [465, 587].contains(account.smtpPort) else {
            throw MailError.insecureServer("SMTP må bruke port 465 eller 587 (kryptert).")
        }

        let conn = SecureConnection(host: account.smtpHost, port: account.smtpPort)
        defer { conn.close() }
        if account.smtpPort == 465 { conn.startTLS() }

        try await expect(conn, 220)
        // Vi sender ikke Macens navn eller IP til serveren (personvern).
        var caps = try await command(conn, "EHLO [127.0.0.1]", expect: 250)

        if !conn.isEncrypted {
            guard caps.contains(where: { $0.uppercased().hasPrefix("STARTTLS") }) else {
                throw MailError.insecureServer("Serveren tilbyr ikke kryptering (STARTTLS).")
            }
            _ = try await command(conn, "STARTTLS", expect: 220)
            conn.startTLS()
            caps = try await command(conn, "EHLO [127.0.0.1]", expect: 250)
        }

        // Autentisering – først nå, når forbindelsen garantert er kryptert.
        let authLine = caps.first { $0.uppercased().hasPrefix("AUTH") }?.uppercased() ?? ""
        if authLine.contains("PLAIN") {
            let token = Data("\0\(account.username)\0\(password)".utf8).base64EncodedString()
            _ = try await command(conn, "AUTH PLAIN \(token)", expect: 235, redact: true)
        } else if authLine.contains("LOGIN") {
            _ = try await command(conn, "AUTH LOGIN", expect: 334)
            _ = try await command(conn, Data(account.username.utf8).base64EncodedString(), expect: 334, redact: true)
            _ = try await command(conn, Data(password.utf8).base64EncodedString(), expect: 235, redact: true)
        } else {
            throw MailError.server("Serveren støtter ingen innloggingsmetode appen kjenner.")
        }

        _ = try await command(conn, "MAIL FROM:<\(account.email)>", expect: 250)
        for r in recipients {
            _ = try await command(conn, "RCPT TO:<\(r)>", expect: 250, alsoOK: [251])
        }
        _ = try await command(conn, "DATA", expect: 354)
        try await conn.write(build(message, account: account) + "\r\n.\r\n")
        try await expect(conn, 250)
        _ = try? await command(conn, "QUIT", expect: 221)
    }

    // MARK: - Bygge meldingen

    static func build(_ m: OutgoingMessage, account: Account) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        let domain = account.email.split(separator: "@").last.map(String.init) ?? "localhost"

        var h: [String] = []
        let name = sanitizeHeader(account.displayName)
        h.append("From: " + (name.isEmpty ? "<\(account.email)>" : "\(encodeHeader(name, quoteIfASCII: true)) <\(account.email)>"))
        h.append("To: " + m.to.joined(separator: ", "))
        if !m.cc.isEmpty { h.append("Cc: " + m.cc.joined(separator: ", ")) }
        h.append("Subject: " + encodeHeader(sanitizeHeader(m.subject)))
        h.append("Date: " + df.string(from: Date()))
        h.append("Message-ID: <\(UUID().uuidString)@\(domain)>")
        if let r = m.inReplyTo, !r.isEmpty {
            let clean = sanitizeHeader(r)
            h.append("In-Reply-To: \(clean)")
            h.append("References: \(clean)")
        }
        h.append("MIME-Version: 1.0")
        h.append("Content-Type: text/plain; charset=utf-8")
        h.append("Content-Transfer-Encoding: base64")

        // Base64 gjør at innholdet aldri kan tolkes som SMTP-kommandoer.
        let b64 = Data(m.body.replacingOccurrences(of: "\r\n", with: "\n")
                             .replacingOccurrences(of: "\n", with: "\r\n").utf8).base64EncodedString()
        var lines: [String] = []
        var idx = b64.startIndex
        while idx < b64.endIndex {
            let end = b64.index(idx, offsetBy: 76, limitedBy: b64.endIndex) ?? b64.endIndex
            lines.append(String(b64[idx..<end]))
            idx = end
        }
        return h.joined(separator: "\r\n") + "\r\n\r\n" + lines.joined(separator: "\r\n")
    }

    /// Hindrer "header injection" – at noen smugler inn ekstra hoder via linjeskift.
    static func sanitizeHeader(_ s: String) -> String {
        s.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    static func isSafeAddress(_ a: String) -> Bool {
        let forbidden = CharacterSet(charactersIn: "<>\r\n\t ,;\"()")
        guard a.rangeOfCharacter(from: forbidden) == nil, a.count <= 254 else { return false }
        let parts = a.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".")
    }

    private static func encodeHeader(_ s: String, quoteIfASCII: Bool = false) -> String {
        if s.allSatisfy({ $0.isASCII }) {
            if quoteIfASCII {
                return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
            }
            return s
        }
        return "=?UTF-8?B?\(Data(s.utf8).base64EncodedString())?="
    }

    // MARK: - Protokoll

    @discardableResult
    private static func command(_ conn: SecureConnection, _ cmd: String, expect code: Int,
                                alsoOK: [Int] = [], redact: Bool = false) async throws -> [String] {
        guard !cmd.contains("\r"), !cmd.contains("\n") else {
            throw MailError.invalidInput("Ugyldige tegn i kommando.")
        }
        try await conn.write(cmd + "\r\n")
        do {
            return try await expect(conn, code, alsoOK: alsoOK)
        } catch MailError.server(let msg) where redact {
            _ = msg
            throw MailError.server("Innlogging avvist. Sjekk brukernavn og app-passord.")
        }
    }

    /// Leser et (eventuelt flerlinjers) svar og returnerer teksten etter koden.
    @discardableResult
    private static func expect(_ conn: SecureConnection, _ code: Int, alsoOK: [Int] = []) async throws -> [String] {
        var lines: [String] = []
        var got = 0
        while true {
            let line = try await conn.readLine()
            guard line.count >= 3, let c = Int(line.prefix(3)) else { throw MailError.server(line) }
            got = c
            lines.append(String(line.dropFirst(4)))
            if line.count == 3 || line[line.index(line.startIndex, offsetBy: 3)] == " " { break }
        }
        guard got == code || alsoOK.contains(got) else {
            throw MailError.server("\(got) " + lines.joined(separator: " "))
        }
        return lines
    }
}
