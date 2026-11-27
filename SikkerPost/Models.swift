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

    static let defaultsKey = "account.v1"

    static func load() -> Account? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(Account.self, from: data)
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Account.defaultsKey)
        }
    }

    static func remove() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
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
                 note: "Krever totrinnsbekreftelse og et «app-passord» fra myaccount.google.com/apppasswords."),
        Provider(id: "icloud", name: "iCloud", imapHost: "imap.mail.me.com", imapPort: 993,
                 smtpHost: "smtp.mail.me.com", smtpPort: 587,
                 note: "Lag et app-spesifikt passord på account.apple.com."),
        Provider(id: "outlook", name: "Outlook / Hotmail", imapHost: "outlook.office365.com", imapPort: 993,
                 smtpHost: "smtp-mail.outlook.com", smtpPort: 587,
                 note: "Microsoft krever stadig oftere OAuth. Fungerer passord ikke, se README."),
        Provider(id: "fastmail", name: "Fastmail", imapHost: "imap.fastmail.com", imapPort: 993,
                 smtpHost: "smtp.fastmail.com", smtpPort: 465,
                 note: "Lag et app-passord under Settings → Privacy & Security."),
        Provider(id: "custom", name: "Annen", imapHost: "", imapPort: 993,
                 smtpHost: "", smtpPort: 465,
                 note: "Fyll inn serverne fra e-postleverandøren din. Kun krypterte porter er tillatt.")
    ]
}

struct MessageSummary: Identifiable, Hashable {
    let uid: UInt32
    var from: String
    var subject: String
    var date: Date?
    var seen: Bool
    var replyTo: String = ""
    var authResults: String = ""
    var id: UInt32 { uid }
}

struct Attachment: Hashable {
    let filename: String
    let mimeType: String
    let size: Int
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
}
