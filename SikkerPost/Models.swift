import Foundation

/// Innstillinger for en konto. Passordet lagres ALDRI her, kun i macOS-nøkkelringen.
struct Account: Codable, Equatable {
    var email: String
    var displayName: String
    var username: String
    var imapHost: String
    var imapPort: Int = 993          // Kun kryptert IMAP (implisitt TLS)
    var smtpHost: String
    var smtpPort: Int = 465          // 465 = implisitt TLS, 587 = STARTTLS (påkrevd)
    /// Signaturen som settes inn nederst i nye e-poster fra denne kontoen.
    var signature: String? = nil
    /// Innloggingsmåte: nil = passord/app-passord, "google" = Logg inn med Google (refresh token i nøkkelringen).
    var auth: String? = nil

    var usesGoogle: Bool { auth == GoogleOAuth.authKind }

    /// Den gamle nøkkelen fra da appen bare hadde én konto. Leses én gang og flyttes over.
    static let defaultsKey = "account.v1"
    static let listKey = "accounts.v1"
    static let activeKey = "activeAccount.v1"

    /// Navnet som vises i kontovelgeren.
    var label: String { displayName.isEmpty ? email : displayName }

    static func loadAll() -> [Account] {
        if let data = UserDefaults.standard.data(forKey: listKey),
           let list = try? JSONDecoder().decode([Account].self, from: data) {
            return list
        }
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let old = try? JSONDecoder().decode(Account.self, from: data) else { return [] }
        saveAll([old])
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        return [old]
    }

    static func saveAll(_ list: [Account]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: listKey)
        }
    }

    /// Kontoen som var åpen sist, ellers den første.
    static func initialActive(in list: [Account]) -> Account? {
        let email = UserDefaults.standard.string(forKey: activeKey)
        return list.first { $0.email == email } ?? list.first
    }
}

/// Ferdigutfylte serverinnstillinger for vanlige leverandører.
struct Provider: Identifiable, Hashable {
    let id: String
    let name: String
    let imapHost: String
    let imapPort: Int
    let smtpHost: String
    let smtpPort: Int
    let note: String

    static let all: [Provider] = [
        Provider(id: "gmail", name: "Gmail", imapHost: "imap.gmail.com", imapPort: 993,
                 smtpHost: "smtp.gmail.com", smtpPort: 465,
                 note: "Logg inn med Google (anbefalt), eller bruk et «app-passord» fra myaccount.google.com/apppasswords (krever totrinnsbekreftelse)."),
        Provider(id: "icloud", name: "iCloud", imapHost: "imap.mail.me.com", imapPort: 993,
                 smtpHost: "smtp.mail.me.com", smtpPort: 587,
                 note: "Lag et app-spesifikt passord på account.apple.com."),
        Provider(id: "outlook", name: "Outlook / Hotmail", imapHost: "outlook.office365.com", imapPort: 993,
                 smtpHost: "smtp-mail.outlook.com", smtpPort: 587,
                 note: "Microsoft krever stadig oftere OAuth. Fungerer passord ikke, se README."),
        Provider(id: "fastmail", name: "Fastmail", imapHost: "imap.fastmail.com", imapPort: 993,
                 smtpHost: "smtp.fastmail.com", smtpPort: 465,
                 note: "Lag et app-passord under Settings → Privacy & Security."),
        Provider(id: "domeneshop", name: "Domeneshop", imapHost: "imap.domeneshop.no", imapPort: 993,
                 smtpHost: "smtp.domeneshop.no", smtpPort: 587,
                 note: "Brukernavnet er det Domeneshop kaller «brukernavn» for e-postkontoen (ofte noe som «navn1x»), og passordet for e-postkontoen."),
        Provider(id: "custom", name: "Annen (IMAP)", imapHost: "", imapPort: 993,
                 smtpHost: "", smtpPort: 465,
                 note: "Fyll inn serverne fra e-postleverandøren din. Kun krypterte porter er tillatt.")
    ]
}

struct MessageSummary: Identifiable, Hashable {
    /// Nøkkelen i lista. Vanligvis UID-en på serveren; i «Alle innbokser» et eget løpenummer (se serverUID).
    var uid: UInt32
    var from: String
    var subject: String
    var date: Date?
    var seen: Bool
    var flagged: Bool = false
    /// Du har svart på e-posten (IMAP-flagget \\Answered).
    var answered: Bool = false
    var replyTo: String = ""
    var authResults: String = ""
    var to: String = ""
    /// Starten av teksten, vist i lista.
    var preview: String = ""
    /// Litt lengre tekstutdrag enn `preview`, brukt av spamfilteret (holdes bare i minnet).
    var snippet: String = ""
    /// Serverens egen spammerking (X-Spam-Flag/X-Spam-Status) og om det er et nyhetsbrev (List-Unsubscribe).
    var serverSaysSpam: Bool = false
    var isBulk: Bool = false
    /// Kontoen og mappen e-posten ligger i (fylles ut av MailStore).
    var accountEmail: String = ""
    var folderPath: String = ""
    /// UID-en på serveren når `uid` er et løpenummer (felles innboks). 0 = samme som `uid`.
    var serverUID: UInt32 = 0
    /// Til samtalevisning: Message-ID, In-Reply-To, References og Gmails tråd-ID.
    var messageID: String = ""
    var inReplyTo: String = ""
    var references: String = ""
    var gmThreadID: UInt64? = nil
    /// Størrelsen på hele e-posten i byte (RFC822.SIZE). 0 = ukjent.
    var size: Int = 0
    var id: UInt32 { uid }
    var realUID: UInt32 { serverUID == 0 ? uid : serverUID }
}

/// Et vedlegg i en mottatt e-post. Innholdet holdes bare i minnet til du velger å lagre det.
struct Attachment: Identifiable, Hashable {
    let id = UUID()
    let filename: String
    let mimeType: String
    let data: Data
    var size: Int { data.count }
}

struct MessageBody {
    var from: String
    var to: String
    var cc: String
    var subject: String
    var date: Date?
    var messageID: String
    var plainText: String?
    var html: String?
    var attachments: [Attachment]
    var replyTo: String = ""
    var authResults: String = ""
    /// Kontoen e-posten ble hentet fra. Svar sendes fra denne kontoen.
    var accountEmail: String = ""
    /// Kalenderinvitasjon (text/calendar) i e-posten, hvis den har en.
    var calendar: String? = nil
    /// S/MIME: kryptert og/eller signert, og om signaturen stemmer.
    var security: SecurityInfo? = nil
}

/// En mappe på e-postserveren.
struct MailFolder: Identifiable, Hashable {
    /// Rekkefølgen her er rekkefølgen i mapperuta.
    enum Kind: Int {
        case inbox, drafts, sent, flagged, archive, junk, trash, other
    }

    let path: String
    let kind: Kind
    var id: String { path }

    static let inbox = MailFolder(path: "INBOX", kind: .inbox)

    var displayName: String {
        switch kind {
        case .inbox: return "Innboks"
        case .drafts: return "Utkast"
        case .sent: return "Sendte elementer"
        case .flagged: return "Merket med stjerne"
        case .archive: return "Arkiv"
        case .junk: return "Søppelpost"
        case .trash: return "Slettede elementer"
        case .other:
            let decoded = MailFolder.decodeModifiedUTF7(path)
            return decoded.replacingOccurrences(of: "[Gmail]/", with: "")
        }
    }

    var icon: String {
        switch kind {
        case .inbox: return "tray"
        case .drafts: return "doc"
        case .sent: return "paperplane"
        case .flagged: return "star"
        case .archive: return "archivebox"
        case .junk: return "xmark.bin"
        case .trash: return "trash"
        case .other: return "folder"
        }
    }

    /// Motsatt vei: «Kjøp» → «Kj&APg-p». Brukes når en ny mappe lages.
    static func encodeModifiedUTF7(_ s: String) -> String {
        var out = ""
        var pending: [UInt16] = []
        func flush() {
            guard !pending.isEmpty else { return }
            var data = Data()
            for u in pending { data.append(UInt8(u >> 8)); data.append(UInt8(u & 0xFF)) }
            let b64 = data.base64EncodedString()
                .replacingOccurrences(of: "=", with: "")
                .replacingOccurrences(of: "/", with: ",")
            out += "&" + b64 + "-"
            pending = []
        }
        for scalar in s.unicodeScalars {
            if scalar.value >= 0x20 && scalar.value <= 0x7E {
                flush()
                out += scalar == "&" ? "&-" : String(scalar)
            } else {
                pending.append(contentsOf: Array(String(scalar).utf16))
            }
        }
        flush()
        return out
    }

    /// IMAP-mappenavn med æ, ø, å er kodet som «modified UTF-7» (RFC 3501), f.eks. «Kj&APg-p» = «Kjøp».
    static func decodeModifiedUTF7(_ s: String) -> String {
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            guard c == "&", let dash = s[i...].firstIndex(of: "-") else {
                out.append(c)
                i = s.index(after: i)
                continue
            }
            let encoded = s[s.index(after: i)..<dash]
            if encoded.isEmpty {
                out.append("&")
            } else {
                var b64 = encoded.replacingOccurrences(of: ",", with: "/")
                while b64.count % 4 != 0 { b64.append("=") }
                if let data = Data(base64Encoded: b64),
                   let text = String(data: data, encoding: .utf16BigEndian) {
                    out += text
                } else {
                    out += "&" + encoded + "-"
                }
            }
            i = s.index(after: dash)
        }
        return out
    }
}
