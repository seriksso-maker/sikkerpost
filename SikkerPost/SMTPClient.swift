import Foundation
import Security

import UniformTypeIdentifiers
import AppKit

struct OutgoingMessage {
    var to: [String]
    var cc: [String]
    var subject: String
    var body: String
    var inReplyTo: String?
    var attachments: [OutgoingAttachment] = []
    /// Fast Message-ID (brukes for utkast og planlagt sending). nil = lages ny.
    var messageID: String? = nil
    /// HTML-utgaven. Når den finnes sendes både tekst og HTML (multipart/alternative).
    var html: String? = nil
    /// Svar på en kalenderinvitasjon (iCalendar, METHOD:REPLY). Sendes som text/calendar ved siden av teksten.
    var calendar: String? = nil
    /// S/MIME: signer med sertifikatet ditt / krypter til mottakerne.
    var sign = false
    var encrypt = false
}

/// En fil som skal sendes med e-posten. Holdes bare i minnet til e-posten er sendt.
struct OutgoingAttachment: Identifiable, Hashable {
    let id = UUID()
    let filename: String
    let mimeType: String
    let data: Data

    // Sammenlignes på id, så store vedlegg ikke sammenlignes byte for byte mens du skriver.
    static func == (a: OutgoingAttachment, b: OutgoingAttachment) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Gmail og de fleste andre godtar 25 MB, men vedlegg blir ca. 1/3 større når de sendes.
    static let maxTotalBytes = 18 * 1024 * 1024

    static func from(url: URL) throws -> OutgoingAttachment {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return OutgoingAttachment(filename: url.lastPathComponent, mimeType: type, data: data)
    }

    /// Lar brukeren velge filer i Finder. Appen får bare lese filene som velges.
    @MainActor static func pick() -> [OutgoingAttachment] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "Legg ved"
        panel.message = "Velg filer som skal legges ved e-posten"
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.compactMap { try? from(url: $0) }
    }

    static func sizeText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// Minimal SMTP-klient (RFC 5321). Sender aldri passord eller e-post ukryptert:
/// port 465 bruker TLS fra start, port 587 krever STARTTLS ellers avbrytes sendingen.
enum SMTPClient {

    /// Sender e-posten og gir tilbake den ferdige e-posten (til kopien i Sendt).
    @discardableResult
    static func send(_ message: OutgoingMessage, account: Account, password: String) async throws -> String {
        var raw = build(message, account: account)
        if message.sign || message.encrypt {
            let identity = SMIME.identity(for: account.email)
            if message.sign && identity == nil {
                throw MailError.invalidInput("Fant ikke S/MIME-sertifikatet ditt for \(account.email) i Nøkkelring, så e-posten kan ikke signeres.")
            }
            var certs: [SecCertificate] = []
            if message.encrypt {
                for r in message.to + message.cc {
                    guard let c = CertificateBook.certificate(for: r) else {
                        throw MailError.invalidInput("Mangler sertifikatet til \(r), så e-posten kan ikke krypteres.")
                    }
                    certs.append(c)
                }
                // Også til deg selv, så du kan lese den i Sendt.
                var mine: SecCertificate?
                if let identity { SecIdentityCopyCertificate(identity, &mine) }
                if let mine = mine ?? CertificateBook.certificate(for: account.email) { certs.append(mine) }
            }
            raw = try SMIME.protect(raw, sign: message.sign ? identity : nil, encryptFor: certs)
        }
        try await sendRaw(raw, recipients: message.to + message.cc, account: account, password: password)
        return raw
    }

    /// Sjekker bare at innloggingen for sending virker (sender ingenting).
    static func testLogin(account: Account, password: String) async throws {
        try await sendRaw("", recipients: [account.email], account: account, password: password, loginOnly: true)
    }

    /// Sender en ferdig bygget e-post (f.eks. en planlagt e-post hentet fra «Utkast»).
    static func sendRaw(_ data: String, recipients: [String], account: Account, password: String,
                        loginOnly: Bool = false) async throws {
        guard !recipients.isEmpty else { throw MailError.invalidInput("Legg inn minst én mottaker.") }
        for addr in recipients + [account.email] where !isSafeAddress(addr) {
            throw MailError.invalidInput("Ugyldig e-postadresse: \(addr)")
        }
        guard [465, 587].contains(account.smtpPort) else {
            throw MailError.insecureServer("SMTP må bruke port 465 eller 587 (kryptert).")
        }

        let conn = SecureConnection(host: account.smtpHost, port: account.smtpPort)
        defer { conn.close() }
        if account.smtpPort == 465 { try conn.startTLS() }

        try await expect(conn, 220)
        // Vi sender ikke Macens navn eller IP til serveren (personvern).
        var caps = try await command(conn, "EHLO [127.0.0.1]", expect: 250)

        if !conn.isEncrypted {
            guard caps.contains(where: { $0.uppercased().hasPrefix("STARTTLS") }) else {
                throw MailError.insecureServer("Serveren tilbyr ikke kryptering (STARTTLS).")
            }
            _ = try await command(conn, "STARTTLS", expect: 220)
            try conn.startTLS()
            caps = try await command(conn, "EHLO [127.0.0.1]", expect: 250)
        }

        // Autentisering – først nå, når forbindelsen garantert er kryptert.
        let authLine = caps.first { $0.uppercased().hasPrefix("AUTH") }?.uppercased() ?? ""
        if account.usesGoogle {
            let token = try await GoogleOAuth.accessToken(refreshToken: password)
            do {
                _ = try await command(conn, "AUTH XOAUTH2 \(GoogleOAuth.xoauth2(user: account.email, token: token))",
                                      expect: 235, redact: true)
            } catch {
                throw MailError.server("Google godtok ikke innloggingen for sending. Fjern kontoen og logg inn med Google på nytt.")
            }
        } else if authLine.contains("PLAIN") {
            let token = Data("\0\(account.username)\0\(password)".utf8).base64EncodedString()
            _ = try await command(conn, "AUTH PLAIN \(token)", expect: 235, redact: true)
        } else if authLine.contains("LOGIN") {
            _ = try await command(conn, "AUTH LOGIN", expect: 334)
            _ = try await command(conn, Data(account.username.utf8).base64EncodedString(), expect: 334, redact: true)
            _ = try await command(conn, Data(password.utf8).base64EncodedString(), expect: 235, redact: true)
        } else {
            throw MailError.server("Serveren støtter ingen innloggingsmetode appen kjenner.")
        }

        if loginOnly {
            _ = try? await command(conn, "QUIT", expect: 221)
            return
        }
        _ = try await command(conn, "MAIL FROM:<\(account.email)>", expect: 250)
        for r in recipients {
            _ = try await command(conn, "RCPT TO:<\(r)>", expect: 250, alsoOK: [251])
        }
        _ = try await command(conn, "DATA", expect: 354)
        // «Dot-stuffing»: en linje som begynner med punktum får et ekstra punktum (RFC 5321 4.5.2).
        var text = data.replacingOccurrences(of: "\r\n.", with: "\r\n..")
        if text.hasPrefix(".") { text = "." + text }
        if !text.hasSuffix("\r\n") { text += "\r\n" }
        try await conn.write(text + ".\r\n", timeout: 600)
        try await expect(conn, 250)
        _ = try? await command(conn, "QUIT", expect: 221)
    }

    // MARK: - Bygge meldingen

    static func build(_ m: OutgoingMessage, account: Account) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"

        var h: [String] = []
        let name = sanitizeHeader(account.displayName)
        h.append("From: " + (name.isEmpty ? "<\(account.email)>" : "\(encodeHeader(name, quoteIfASCII: true)) <\(account.email)>"))
        h.append("To: " + sanitizeHeader(m.to.joined(separator: ", ")))
        if !m.cc.isEmpty { h.append("Cc: " + sanitizeHeader(m.cc.joined(separator: ", "))) }
        h.append("Subject: " + encodeHeader(sanitizeHeader(m.subject)))
        h.append("Date: " + df.string(from: Date()))
        h.append("Message-ID: " + (m.messageID.map(sanitizeHeader) ?? newMessageID(for: account)))
        if let r = m.inReplyTo, !r.isEmpty {
            let clean = sanitizeHeader(r)
            h.append("In-Reply-To: \(clean)")
            h.append("References: \(clean)")
        }
        h.append("MIME-Version: 1.0")

        // Base64 gjør at innholdet aldri kan tolkes som SMTP-kommandoer.
        let text = base64Lines(Data(m.body.replacingOccurrences(of: "\r\n", with: "\n")
                                          .replacingOccurrences(of: "\n", with: "\r\n").utf8))
        // Selve teksten: bare tekst, eller tekst + HTML (programmet hos mottakeren velger).
        let mainHeaders: String
        let mainBody: String
        if let ics = m.calendar, !ics.isEmpty {
            let alt = "sentiq-cal-" + UUID().uuidString
            mainHeaders = "Content-Type: multipart/alternative; boundary=\"\(alt)\""
            mainBody = "--\(alt)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n" + text
                + "\r\n--\(alt)\r\nContent-Type: text/calendar; method=REPLY; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n"
                + base64Lines(Data(ics.utf8)) + "\r\n--\(alt)--"
        } else if let html = m.html, !html.isEmpty {
            let alt = "sentiq-alt-" + UUID().uuidString
            let htmlData = Data(html.replacingOccurrences(of: "\r\n", with: "\n")
                                    .replacingOccurrences(of: "\n", with: "\r\n").utf8)
            mainHeaders = "Content-Type: multipart/alternative; boundary=\"\(alt)\""
            mainBody = "--\(alt)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n" + text
                + "\r\n--\(alt)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n"
                + base64Lines(htmlData) + "\r\n--\(alt)--"
        } else {
            mainHeaders = "Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: base64"
            mainBody = text
        }

        guard !m.attachments.isEmpty else {
            h.append(mainHeaders)
            return h.joined(separator: "\r\n") + "\r\n\r\n" + mainBody
        }

        let boundary = "sentiq-" + UUID().uuidString
        h.append("Content-Type: multipart/mixed; boundary=\"\(boundary)\"")
        var parts: [String] = []
        parts.append(mainHeaders + "\r\n\r\n" + mainBody)
        for a in m.attachments {
            let name = sanitizeHeader(a.filename).replacingOccurrences(of: "\"", with: "")
            let mime = a.mimeType.range(of: "^[A-Za-z0-9!#$&^_.+-]+/[A-Za-z0-9!#$&^_.+-]+$", options: .regularExpression) != nil
                ? a.mimeType : "application/octet-stream"
            let nameParam: String
            if name.allSatisfy({ $0.isASCII }) {
                nameParam = "filename=\"\(name)\""
            } else {
                // RFC 2231: filnavn med æøå o.l.
                let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
                let encoded = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? "vedlegg"
                nameParam = "filename*=UTF-8''\(encoded)"
            }
            parts.append("Content-Type: \(mime); name=\"\(encodeHeader(name))\"\r\n"
                         + "Content-Disposition: attachment; \(nameParam)\r\n"
                         + "Content-Transfer-Encoding: base64\r\n\r\n"
                         + base64Lines(a.data))
        }
        let body = parts.map { "--\(boundary)\r\n" + $0 }.joined(separator: "\r\n") + "\r\n--\(boundary)--"
        return h.joined(separator: "\r\n") + "\r\n\r\nDette er en e-post i flere deler (MIME).\r\n" + body
    }

    /// En ny, unik Message-ID for kontoen.
    static func newMessageID(for account: Account) -> String {
        let domain = account.email.split(separator: "@").last.map(String.init) ?? "localhost"
        return "<\(UUID().uuidString)@\(domain)>"
    }

    /// Setter dagens dato i Date-hodet (brukes når en planlagt e-post sendes).
    static func refreshDateHeader(_ raw: String) -> String {
        guard let end = raw.range(of: "\r\n\r\n") else { return raw }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        var lines = raw[..<end.lowerBound].components(separatedBy: "\r\n")
        if let i = lines.firstIndex(where: { $0.lowercased().hasPrefix("date:") }) {
            lines[i] = "Date: " + df.string(from: Date())
        }
        return lines.joined(separator: "\r\n") + raw[end.lowerBound...]
    }

    /// Base64 i linjer på 76 tegn, som e-poststandarden krever.
    private static func base64Lines(_ data: Data) -> String {
        data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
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
