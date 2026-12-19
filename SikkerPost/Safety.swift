import Foundation

/// Hvor mye vi stoler på avsenderen av en e-post.
enum TrustLevel {
    case trusted     // Du har selv sagt at du stoler på avsenderen
    case known       // Du har sendt e-post til denne adressen før
    case verified    // E-postserveren bekreftet at avsenderen er ekte (DMARC/DKIM)
    case unknown     // Ny avsender, ikke bekreftet, men ingen faresignaler
    case suspicious  // Ett eller flere faresignaler
}

/// Om e-postserveren kunne bekrefte at avsenderadressen er ekte.
enum AuthStatus {
    case pass, fail, none
}

struct SafetyAssessment: Equatable {
    let level: TrustLevel
    let auth: AuthStatus
    /// Forklaringer i klartekst når e-posten er mistenkelig.
    let reasons: [String]

    var label: String {
        switch level {
        case .trusted: return "Godkjent av deg"
        case .known: return "Kjent avsender"
        case .verified: return "Bekreftet avsender"
        case .unknown: return "Ny avsender"
        case .suspicious: return "Mistenkelig avsender"
        }
    }

    var authText: String {
        switch auth {
        case .pass: return "Avsender bekreftet av e-postserveren"
        case .fail: return "Avsender kunne ikke bekreftes"
        case .none: return "Avsender ikke bekreftet"
        }
    }
}

/// Enkle, forklarbare sjekker mot svindel og forfalskede avsendere.
/// Alt skjer lokalt på Macen. Ingenting sendes noe sted.
enum Safety {
    static func assess(from: String, replyTo: String, subject: String, authResults: String,
                       known: Set<String>, trusted: Set<String>) -> SafetyAssessment {
        let address = MIME.address(from: from).lowercased()
        let fromDomain = domain(of: address)
        let auth = authStatus(authResults, fromDomain: fromDomain)

        if trusted.contains(address) {
            return SafetyAssessment(level: .trusted, auth: auth, reasons: [])
        }
        let isKnown = known.contains(address)

        var reasons: [String] = []
        if auth == .fail {
            reasons.append("E-postserveren kunne ikke bekrefte at e-posten kommer fra \(fromDomain). Avsenderen kan være forfalsket.")
        }
        // "Banken <kundeservice@banken.no>" <svindel@annet.net>
        let name = MIME.displayName(from: from)
        if let shown = emailAddresses(in: name).first(where: { !sameOrganization(domain(of: $0), fromDomain) }) {
            reasons.append("Navnet viser adressen \(shown), men e-posten kommer egentlig fra \(address).")
        }
        if !isKnown && auth != .pass {
            let reply = MIME.address(from: replyTo).lowercased()
            if reply.contains("@"), !sameOrganization(domain(of: reply), fromDomain) {
                reasons.append("Hvis du svarer, går svaret til \(reply) og ikke til avsenderen.")
            }
            if looksUrgent(subject) {
                reasons.append("Emnet prøver å få deg til å handle raskt, for eksempel logge inn, bekrefte noe eller betale.")
            }
        }

        let level: TrustLevel
        if !reasons.isEmpty {
            level = .suspicious
            if !isKnown && !known.isEmpty {
                reasons.append("Du har ikke sendt e-post til denne avsenderen før.")
            }
        } else if isKnown {
            level = .known
        } else if auth == .pass {
            level = .verified
        } else {
            level = .unknown
        }
        return SafetyAssessment(level: level, auth: auth, reasons: reasons)
    }

    /// Leser Authentication-Results-hodet som e-postserveren (f.eks. Gmail) har lagt til.
    static func authStatus(_ header: String, fromDomain: String) -> AuthStatus {
        let h = header.lowercased()
        guard !h.isEmpty else { return .none }
        if h.contains("dmarc=pass") { return .pass }
        if h.contains("dmarc=fail") { return .fail }
        if h.contains("dkim=pass") {
            let signers = values(after: "header.d=", in: h) + values(after: "header.i=@", in: h)
            if signers.contains(where: { sameOrganization($0, fromDomain) }) { return .pass }
        }
        if h.contains("spf=fail") && !h.contains("dkim=pass") { return .fail }
        return .none
    }

    /// Regulære uttrykk lages én gang (det er tregt å lage dem for hver e-post).
    private static let remoteContentRegex = try? NSRegularExpression(
        pattern: #"(<img[^>]*\ssrc\s*=\s*["']?\s*(https?:)?//)|(url\(\s*["']?\s*(https?:)?//)"#, options: [.caseInsensitive])
    private static let addressRegex = try? NSRegularExpression(
        pattern: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(\.[A-Za-z0-9\-]+)+"#)

    /// Antall bilder og andre ting fra internett som ble stoppet (ofte sporingspiksler).
    static func blockedRemoteContent(in html: String?) -> Int {
        guard let html, !html.isEmpty else { return 0 }
        guard let regex = remoteContentRegex else { return 0 }
        return regex.numberOfMatches(in: html, range: NSRange(html.startIndex..., in: html))
    }

    static func emailAddresses(in text: String) -> Set<String> {
        guard let regex = addressRegex else { return [] }
        var result = Set<String>()
        for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let r = Range(m.range, in: text) { result.insert(text[r].lowercased()) }
        }
        return result
    }

    // MARK: - Hjelpere

    private static let urgentWords = [
        "sperret", "stengt", "suspendert", "bekreft", "verifiser", "passord", "logg inn", "innlogging",
        "haster", "umiddelbart", "siste varsel", "betal nå", "forfalt", "pakken din venter", "toll",
        "suspended", "locked", "verify", "confirm", "password", "urgent", "immediately", "unusual activity"
    ]

    static func looksUrgent(_ subject: String) -> Bool {
        let s = subject.lowercased()
        return urgentWords.contains { s.contains($0) }
    }

    static func domain(of address: String) -> String {
        guard let at = address.lastIndex(of: "@") else { return "" }
        return address[address.index(after: at)...]
            .trimmingCharacters(in: CharacterSet(charactersIn: " <>\"'"))
            .lowercased()
    }

    /// "nyhetsbrev.butikken.no" og "butikken.no" regnes som samme avsender.
    static func sameOrganization(_ a: String, _ b: String) -> Bool {
        if a.isEmpty || b.isEmpty { return true }
        func base(_ d: String) -> String { d.split(separator: ".").suffix(2).joined(separator: ".") }
        return base(a) == base(b)
    }

    private static func values(after key: String, in text: String) -> [String] {
        var result: [String] = []
        var rest = text[...]
        while let r = rest.range(of: key) {
            let value = rest[r.upperBound...].prefix { !" ;)\t".contains($0) }
            if !value.isEmpty { result.append(String(value)) }
            rest = rest[r.upperBound...]
        }
        return result
    }
}
