package no.steinar.mailpulse

import org.json.JSONObject

/** Ferdige innstillinger for vanlige e-postleverandører. */
enum class Provider(val label: String, val imapHost: String, val smtpHost: String, val smtpPort: Int) {
    GMAIL("Gmail", "imap.gmail.com", "smtp.gmail.com", 465),
    DOMENESHOP("Domeneshop", "imap.domeneshop.no", "smtp.domeneshop.no", 587),
    OUTLOOK("Outlook", "outlook.office365.com", "smtp.office365.com", 587),
    ICLOUD("iCloud", "imap.mail.me.com", "smtp.mail.me.com", 587),
    OTHER("Annen", "", "", 587),
}

data class Account(
    val email: String,
    val name: String,
    val username: String,
    val imapHost: String,
    val imapPort: Int,
    val smtpHost: String,
    val smtpPort: Int,
) {
    val isGmail get() = imapHost.endsWith("gmail.com")
    /** Gmail og Outlook lagrer sendt e-post selv; andre servere trenger en kopi i Sendt. */
    val savesSentItself get() = isGmail || imapHost.contains("office365") || imapHost.contains("outlook")

    fun toJson(): JSONObject = JSONObject()
        .put("email", email).put("name", name).put("username", username)
        .put("imapHost", imapHost).put("imapPort", imapPort)
        .put("smtpHost", smtpHost).put("smtpPort", smtpPort)

    companion object {
        fun fromJson(o: JSONObject) = Account(
            email = o.getString("email"),
            name = o.optString("name"),
            username = o.optString("username", o.getString("email")),
            imapHost = o.getString("imapHost"),
            imapPort = o.optInt("imapPort", 993),
            smtpHost = o.getString("smtpHost"),
            smtpPort = o.optInt("smtpPort", 587),
        )
    }
}

enum class FolderKind { INBOX, DRAFTS, SENT, FLAGGED, ARCHIVE, ALL, JUNK, TRASH, OTHER }

data class MailFolder(
    val path: String,
    val name: String,
    val kind: FolderKind,
    val depth: Int,
    val unread: Int = 0,
)

data class MessageSummary(
    val uid: Long,
    val fromName: String,
    val fromAddress: String,
    val subject: String,
    val date: Long,
    val seen: Boolean,
    val flagged: Boolean,
    val answered: Boolean,
    val hasAttachments: Boolean,
    val toAddresses: List<String>,
    val replyTo: String,
    val authResults: String,
    val serverSaysSpam: Boolean,
    val isBulk: Boolean,
    val messageId: String,
) {
    val displayFrom get() = fromName.ifBlank { fromAddress.ifBlank { "(ukjent avsender)" } }
}

class Attachment(
    val name: String,
    val mime: String,
    val data: ByteArray,
)

data class MessageBody(
    val uid: Long,
    val text: String,
    val html: String?,
    val attachments: List<Attachment>,
    val to: String,
    val cc: String,
    val messageId: String,
    val references: String,
)

class OutAttachment(val name: String, val mime: String, val data: ByteArray)

/** En e-post som skrives. */
data class Draft(
    val fromEmail: String,
    val to: String = "",
    val cc: String = "",
    val subject: String = "",
    val body: String = "",
    val inReplyTo: String? = null,
    val references: String? = null,
    val attachments: List<OutAttachment> = emptyList(),
    /** Mappe og UID til e-posten det svares på, så den kan merkes som besvart. */
    val answering: Pair<String, Long>? = null,
)
