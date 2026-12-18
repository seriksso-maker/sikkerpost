import Foundation

/// Tolker e-postformatet (RFC 5322 / MIME). Strukturen leses som Latin-1,
/// som bevarer hver byte uendret, og selve teksten dekodes med riktig tegnsett til slutt.
enum MIME {
    typealias Headers = [(name: String, value: String)]

    // MARK: - Hoder

    static func parseHeaders(_ data: Data) -> Headers {
        parseHeaders(latin1(data))
    }

    static func parseHeaders(_ text: String) -> Headers {
        var headers: Headers = []
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line.isEmpty { continue }
            if line.first == " " || line.first == "\t" {
                if var last = headers.popLast() {
                    last.value += " " + line.trimmingCharacters(in: .whitespaces)
                    headers.append(last)
                }
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers.append((name: name, value: value))
        }
        // Hodene kan være rå UTF-8 (RFC 6532). Prøv å tolke dem slik.
        return headers.map { (name: $0.name, value: utf8IfPossible($0.value)) }
    }

    static func header(_ name: String, in headers: Headers) -> String? {
        headers.first { $0.name == name }?.value
    }

    /// Deler en melding i hode og kropp.
    static func split(_ text: String) -> (headers: String, body: String) {
        if let r = text.range(of: "\r\n\r\n") {
            return (String(text[..<r.lowerBound]), String(text[r.upperBound...]))
        }
        if let r = text.range(of: "\n\n") {
            return (String(text[..<r.lowerBound]), String(text[r.upperBound...]))
        }
        return (text, "")
    }

    /// "text/plain; charset=utf-8; name=\"a.txt\"" -> ("text/plain", ["charset": "utf-8", "name": "a.txt"])
    static func parseParams(_ value: String) -> (main: String, params: [String: String]) {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        for ch in value {
            if ch == "\"" { inQuotes.toggle(); current.append(ch); continue }
            if ch == ";" && !inQuotes { parts.append(current); current = ""; continue }
            current.append(ch)
        }
        parts.append(current)

        let main = parts.first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        var params: [String: String] = [:]
        // RFC 2231-fortsettelser (filename*0*=…; filename*1*=…), brukt av Outlook og Gmail for lange navn.
        var pieces: [String: [(index: Int, value: String, encoded: Bool)]] = [:]
        for p in parts.dropFirst() {
            guard let eq = p.firstIndex(of: "=") else { continue }
            var key = p[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            var val = p[p.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 {
                val = String(val.dropFirst().dropLast())
            }
            let encoded = key.hasSuffix("*")
            if encoded { key = String(key.dropLast()) }
            if let star = key.firstIndex(of: "*"), let n = Int(key[key.index(after: star)...]) {
                pieces[String(key[..<star]), default: []].append((n, val, encoded))
                continue
            }
            // RFC 2231: filename*=utf-8''navn%20med%20mellomrom
            if encoded, let q = val.range(of: "''") {
                val = String(val[q.upperBound...]).removingPercentEncoding ?? val
            }
            params[key] = decodeEncodedWords(val)
        }
        for (key, list) in pieces {
            var bytes = Data()
            var charset = "utf-8"
            for (i, piece) in list.sorted(by: { $0.index < $1.index }).enumerated() {
                var v = piece.value
                if piece.encoded {
                    if i == 0, let q = v.range(of: "'") {
                        charset = String(v[..<q.lowerBound]).lowercased()
                        if let q2 = v.range(of: "'", range: q.upperBound..<v.endIndex) { v = String(v[q2.upperBound...]) }
                    }
                    bytes += percentDecodedBytes(v)
                } else {
                    bytes += Data(v.utf8)
                }
            }
            let text = decodeText(bytes, charset: charset.isEmpty ? "utf-8" : charset)
            if params[key] == nil || !text.isEmpty { params[key] = decodeEncodedWords(text) }
        }
        return (main, params)
    }

    private static func percentDecodedBytes(_ s: String) -> Data {
        let bytes = Array(s.utf8)
        var out = Data()
        var i = 0
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "%"), i + 2 < bytes.count,
               let b = UInt8(String(decoding: bytes[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) {
                out.append(b); i += 3
            } else {
                out.append(bytes[i]); i += 1
            }
        }
        return out
    }

    // MARK: - Hel melding

    /// Kort forhåndsvisning av teksten, laget av starten på e-posten (hodet + de første bytene).
    static func preview(contentType: String, transferEncoding: String, start: Data, maxLength: Int = 500) -> String {
        var raw = Data("Content-Type: \(contentType.isEmpty ? "text/plain" : contentType)\r\n".utf8)
        if !transferEncoding.isEmpty { raw += Data("Content-Transfer-Encoding: \(transferEncoding)\r\n".utf8) }
        raw += Data("\r\n".utf8) + start
        let body = parseMessage(raw)
        var text: String
        if let plain = body.plainText {
            text = plain
        } else if var html = body.html {
            if let r = html.range(of: "<body", options: .caseInsensitive) { html = String(html[r.lowerBound...]) }
            if let r = html.range(of: "<style", options: .caseInsensitive) { html = String(html[..<r.lowerBound]) }
            text = HTMLText.strip(html)
            if let lt = text.lastIndex(of: "<") { text = String(text[..<lt]) }   // avkuttet tagg
        } else {
            return ""
        }
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix(">") }
        let joined = lines.joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return String(joined.prefix(maxLength))
    }

    static func parseMessage(_ data: Data) -> MessageBody {
        let (headerText, bodyText) = split(latin1(data))
        let headers = parseHeaders(headerText)

        var result = MessageBody(
            from: decodeEncodedWords(header("from", in: headers) ?? ""),
            to: decodeEncodedWords(header("to", in: headers) ?? ""),
            cc: decodeEncodedWords(header("cc", in: headers) ?? ""),
            subject: decodeEncodedWords(header("subject", in: headers) ?? ""),
            date: parseDate(header("date", in: headers) ?? ""),
            messageID: header("message-id", in: headers) ?? "",
            plainText: nil, html: nil, attachments: [])

        result.replyTo = decodeEncodedWords(header("reply-to", in: headers) ?? "")
        // Den øverste Authentication-Results er lagt til av vår egen e-postserver.
        result.authResults = header("authentication-results", in: headers) ?? ""
        walk(headers: headers, body: bodyText, into: &result, depth: 0)
        return result
    }

    private static func walk(headers: Headers, body: String, into result: inout MessageBody, depth: Int) {
        guard depth < 20 else { return }   // vern mot ondsinnet dyp nøsting
        let (type, params) = parseParams(header("content-type", in: headers) ?? "text/plain; charset=us-ascii")
        let encoding = (header("content-transfer-encoding", in: headers) ?? "7bit").lowercased()
        let (disposition, dispParams) = parseParams(header("content-disposition", in: headers) ?? "")
        let filename = dispParams["filename"] ?? params["name"]

        // S/MIME-signert: første del er innholdet, andre del er signaturen.
        if type == "multipart/signed", let boundary = params["boundary"], !boundary.isEmpty,
           (params["protocol"] ?? "").lowercased().contains("pkcs7-signature") {
            let parts = splitMultipart(body, boundary: boundary)
            if parts.count >= 2 {
                let (sh, sb) = split(parts[1])
                let sigHeaders = parseHeaders(sh)
                let sigEnc = (header("content-transfer-encoding", in: sigHeaders) ?? "base64").lowercased()
                let sig = decodeTransfer(sb.data(using: .isoLatin1) ?? Data(), encoding: sigEnc)
                let content = parts[0].data(using: .isoLatin1) ?? Data(parts[0].utf8)
                var info = SMIME.verifyDetached(content: content, signature: sig)
                if let old = result.security, old.encrypted { info.encrypted = true }
                result.security = info
                let (h, b) = split(parts[0])
                walk(headers: parseHeaders(h), body: b, into: &result, depth: depth + 1)
                return
            }
        }
        // S/MIME-kryptert (eller signert i én blokk).
        if type == "application/pkcs7-mime" || type == "application/x-pkcs7-mime" {
            let smimeType = (params["smime-type"] ?? "").lowercased()
            if smimeType != "certs-only" {
                let decoded = decodeTransfer(body.data(using: .isoLatin1) ?? Data(body.utf8), encoding: encoding)
                let (content, info) = SMIME.open(decoded)
                var merged = info
                if let old = result.security {
                    merged.encrypted = merged.encrypted || old.encrypted
                    if old.signed && !merged.signed { merged.signed = true; merged.signatureOK = old.signatureOK; merged.trusted = old.trusted; merged.signer = old.signer }
                }
                result.security = merged
                if let content {
                    let (h, b) = split(latin1(content))
                    walk(headers: parseHeaders(h), body: b, into: &result, depth: depth + 1)
                } else {
                    result.plainText = result.plainText ?? "Denne e-posten er kryptert, og MailPulse kunne ikke åpne den."
                }
                return
            }
        }

        if type.hasPrefix("multipart/"), let boundary = params["boundary"], !boundary.isEmpty {
            for part in splitMultipart(body, boundary: boundary) {
                let (h, b) = split(part)
                walk(headers: parseHeaders(h), body: b, into: &result, depth: depth + 1)
            }
            return
        }

        let decoded = decodeTransfer(body.data(using: .isoLatin1) ?? Data(body.utf8), encoding: encoding)
        let isAttachment = disposition == "attachment" || (filename != nil && !type.hasPrefix("text/"))

        if type == "text/calendar" || type == "application/ics"
            || (filename?.lowercased().hasSuffix(".ics") ?? false) {
            if result.calendar == nil { result.calendar = decodeText(decoded, charset: params["charset"] ?? "utf-8") }
            // En invitasjon uten filnavn er ikke et vedlegg; med filnavn vises den også som vedlegg.
            guard filename != nil else { return }
        }
        if !isAttachment && type == "text/plain" && result.plainText == nil {
            result.plainText = decodeText(decoded, charset: params["charset"])
        } else if !isAttachment && type == "text/html" && result.html == nil {
            result.html = decodeText(decoded, charset: params["charset"])
        } else if filename != nil || isAttachment || type == "message/rfc822" {
            let fallback = type == "message/rfc822" ? "e-post.eml" : "vedlegg"
            result.attachments.append(Attachment(filename: filename ?? fallback,
                                                 mimeType: type, data: decoded))
        }
    }

    private static func splitMultipart(_ body: String, boundary: String) -> [String] {
        let delimiter = "--" + boundary
        var parts: [String] = []
        let pieces = body.components(separatedBy: delimiter)
        for piece in pieces.dropFirst() {            // første del er "preamble"
            if piece.hasPrefix("--") { break }      // avsluttende --boundary--
            // Jobb på Unicode-skalarer, slik at CR og LF behandles hver for seg.
            var s = piece
            let scalars = s.unicodeScalars
            if let nl = scalars.firstIndex(of: "\n") {
                s = String(scalars[scalars.index(after: nl)...])   // hopp over resten av delimiter-linjen
            }
            if s.unicodeScalars.last == "\n" {
                s.unicodeScalars.removeLast()
                if s.unicodeScalars.last == "\r" { s.unicodeScalars.removeLast() }
            }
            parts.append(s)
        }
        return parts
    }

    // MARK: - Dekoding

    static func decodeTransfer(_ data: Data, encoding: String) -> Data {
        switch encoding {
        case "base64":
            let cleaned = String(decoding: data, as: UTF8.self).filter { !$0.isWhitespace }
            if let d = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) { return d }
            // Avkuttet (f.eks. bare starten av e-posten til forhåndsvisning): dekod det som er helt.
            return Data(base64Encoded: String(cleaned.prefix(cleaned.count / 4 * 4)), options: .ignoreUnknownCharacters) ?? data
        case "quoted-printable":
            return decodeQuotedPrintable(data, underscoreIsSpace: false)
        default:
            return data
        }
    }

    static func decodeQuotedPrintable(_ data: Data, underscoreIsSpace: Bool) -> Data {
        let bytes = [UInt8](data)
        var out = [UInt8]()
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == UInt8(ascii: "=") {
                if i + 1 < bytes.count, bytes[i + 1] == 0x0A { i += 2; continue }                // myk linjeskift
                if i + 2 < bytes.count, bytes[i + 1] == 0x0D, bytes[i + 2] == 0x0A { i += 3; continue }
                if i + 2 < bytes.count, let h = hex(bytes[i + 1]), let l = hex(bytes[i + 2]) {
                    out.append(h << 4 | l); i += 3; continue
                }
            }
            if underscoreIsSpace && b == UInt8(ascii: "_") { out.append(0x20) } else { out.append(b) }
            i += 1
        }
        return Data(out)
    }

    private static func hex(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 65...70: return c - 55
        case 97...102: return c - 87
        default: return nil
        }
    }

    static func decodeText(_ data: Data, charset: String?) -> String {
        if let charset, let enc = encoding(forCharset: charset), let s = String(data: data, encoding: enc) {
            return s
        }
        if let s = String(data: data, encoding: .utf8) { return s }
        // Avkuttet midt i et tegn? Prøv uten de siste bytene.
        for n in 1...3 where data.count > n {
            if let s = String(data: data.dropLast(n), encoding: .utf8) { return s }
        }
        return latin1(data)
    }

    static func encoding(forCharset name: String) -> String.Encoding? {
        let cf = CFStringConvertIANACharSetNameToEncoding(name.trimmingCharacters(in: .whitespaces) as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    /// Dekoder "=?UTF-8?B?...?=" og "=?iso-8859-1?Q?...?=" i hoder (RFC 2047).
    private static let encodedWordRegex = try? NSRegularExpression(pattern: #"=\?([^?]+)\?([bBqQ])\?([^?]*)\?="#)

    static func decodeEncodedWords(_ input: String) -> String {
        guard input.contains("=?") else { return input }
        // Mellomrom mellom to kodede ord skal fjernes.
        let joined = input.replacingOccurrences(of: #"\?=\s+=\?"#, with: "?==?", options: .regularExpression)
        guard let regex = encodedWordRegex else { return input }

        var output = ""
        var last = joined.startIndex
        let ns = joined as NSString
        for match in regex.matches(in: joined, range: NSRange(location: 0, length: ns.length)) {
            guard let full = Range(match.range, in: joined) else { continue }
            output += joined[last..<full.lowerBound]
            let charset = ns.substring(with: match.range(at: 1))
            let kind = ns.substring(with: match.range(at: 2)).uppercased()
            let payload = ns.substring(with: match.range(at: 3))
            let bytes: Data
            if kind == "B" {
                bytes = Data(base64Encoded: payload, options: .ignoreUnknownCharacters) ?? Data()
            } else {
                bytes = decodeQuotedPrintable(Data(payload.utf8), underscoreIsSpace: true)
            }
            output += decodeText(bytes, charset: charset.components(separatedBy: "*").first)
            last = full.upperBound
        }
        output += joined[last...]
        return output
    }

    static func parseDate(_ s: String) -> Date? {
        var str = s.trimmingCharacters(in: .whitespaces)
        if let paren = str.firstIndex(of: "(") { str = String(str[..<paren]).trimmingCharacters(in: .whitespaces) }
        for f in dateFormatters {
            if let d = f.date(from: str) { return d }
        }
        return nil
    }

    /// Lages én gang (å lage en DateFormatter er tregt, og det skjedde for hver e-post i lista).
    /// Hver har sitt eget format og endres aldri, så de kan brukes fra flere tråder samtidig.
    private static let dateFormatters: [DateFormatter] = [
        "EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z",
        "EEE, d MMM yyyy HH:mm Z", "EEE, d MMM yyyy HH:mm:ss zzz",
    ].map { format in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    // MARK: - Hjelpere

    static func latin1(_ data: Data) -> String {
        String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
    }

    private static func utf8IfPossible(_ latin1String: String) -> String {
        guard latin1String.unicodeScalars.contains(where: { $0.value > 127 }),
              let bytes = latin1String.data(using: .isoLatin1),
              let s = String(data: bytes, encoding: .utf8) else { return latin1String }
        return s
    }

    /// Plukker ut e-postadressen fra "Navn <adresse@eksempel.no>".
    static func address(from s: String) -> String {
        if let open = s.lastIndex(of: "<"), let close = s.lastIndex(of: ">"), open < close {
            return String(s[s.index(after: open)..<close]).trimmingCharacters(in: .whitespaces)
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// Plukker ut visningsnavnet fra "Navn <adresse@eksempel.no>".
    static func displayName(from s: String) -> String {
        if let open = s.lastIndex(of: "<") {
            let name = s[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            if !name.isEmpty { return name }
        }
        return address(from: s)
    }
}
