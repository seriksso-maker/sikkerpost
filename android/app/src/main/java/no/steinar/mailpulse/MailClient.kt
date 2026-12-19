package no.steinar.mailpulse

import android.util.Base64
import com.sun.mail.imap.IMAPFolder
import com.sun.mail.imap.IMAPMessage
import com.sun.mail.imap.IMAPStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.util.Date
import java.util.Properties
import javax.mail.AuthenticationFailedException
import javax.mail.FetchProfile
import javax.mail.Flags
import javax.mail.Folder
import javax.mail.FolderClosedException
import javax.mail.Message
import javax.mail.MessagingException
import javax.mail.Multipart
import javax.mail.Part
import javax.mail.Session
import javax.mail.StoreClosedException
import javax.mail.UIDFolder
import javax.mail.internet.InternetAddress
import javax.mail.internet.MimeBodyPart
import javax.mail.internet.MimeMessage
import javax.mail.internet.MimeMultipart
import javax.mail.internet.MimeUtility
import javax.mail.search.BodyTerm
import javax.mail.search.FromStringTerm
import javax.mail.search.HeaderTerm
import javax.mail.search.OrTerm
import javax.mail.search.SearchTerm
import javax.mail.search.SubjectTerm
import javax.mail.util.ByteArrayDataSource

/**
 * Snakker med e-postserveren over kryptert IMAP (993) og SMTP (465, eller 587 med påkrevd STARTTLS).
 * Serverens sertifikat og navn sjekkes alltid. Alt kjøres i bakgrunnen, én operasjon om gangen per konto.
 */
class MailClient(val account: Account, private val password: String) {
    private val lock = Mutex()
    private var store: IMAPStore? = null
    private val open = LinkedHashMap<String, IMAPFolder>()

    private val session: Session = Session.getInstance(Properties().apply {
        put("mail.from", account.email)
        put("mail.imaps.ssl.enable", "true")
        put("mail.imaps.ssl.checkserveridentity", "true")
        put("mail.imaps.connectiontimeout", "20000")
        put("mail.imaps.timeout", "60000")
        put("mail.imaps.fetchsize", "1048576")
        put("mail.smtp.auth", "true")
        put("mail.smtp.connectiontimeout", "20000")
        put("mail.smtp.timeout", "60000")
        put("mail.smtp.writetimeout", "60000")
        put("mail.smtp.ssl.checkserveridentity", "true")
        if (account.smtpPort == 465) {
            put("mail.smtp.ssl.enable", "true")
        } else {
            put("mail.smtp.starttls.enable", "true")
            put("mail.smtp.starttls.required", "true")
        }
    })

    suspend fun <T> run(block: MailClient.() -> T): T = withContext(Dispatchers.IO) {
        lock.withLock {
            try {
                block()
            } catch (e: FolderClosedException) {
                reset(); block()
            } catch (e: StoreClosedException) {
                reset(); block()
            } catch (e: IllegalStateException) {
                reset(); block()
            }
        }
    }

    private fun reset() {
        open.clear()
        runCatching { store?.close() }
        store = null
    }

    fun close() {
        open.values.forEach { runCatching { it.close(false) } }
        reset()
    }

    private fun connected(): IMAPStore {
        store?.let { if (it.isConnected) return it }
        open.clear()
        val s = session.getStore("imaps") as IMAPStore
        s.connect(account.imapHost, account.imapPort, account.username, password)
        store = s
        return s
    }

    private fun folder(path: String): IMAPFolder {
        open[path]?.let { if (it.isOpen) return it else open.remove(path) }
        // Hold høyst tre mapper åpne, så vi ikke bruker opp serverens tilkoblinger.
        while (open.size >= 3) {
            val oldest = open.keys.first()
            runCatching { open.remove(oldest)?.close(false) }
        }
        val f = connected().getFolder(path) as IMAPFolder
        f.open(Folder.READ_WRITE)
        open[path] = f
        return f
    }

    // MARK: - Mapper

    fun testLogin() {
        connected()
    }

    fun folders(): List<MailFolder> {
        val list = connected().defaultFolder.list("*").map { it as IMAPFolder }
        val result = mutableListOf<MailFolder>()
        for (f in list) {
            val attrs = runCatching { f.attributes.map { it.lowercase() } }.getOrDefault(emptyList())
            if ("\\noselect" in attrs || "\\nonexistent" in attrs) continue
            val kind = kindOf(f.fullName, attrs)
            val sep = runCatching { f.separator }.getOrDefault('/')
            val parts = f.fullName.split(sep)
            var depth = parts.size - 1
            if (parts.size > 1 && (parts[0].equals("INBOX", true) || parts[0] == "[Gmail]" || parts[0] == "[Google Mail]")) depth -= 1
            if (kind != FolderKind.OTHER) depth = 0
            val unread = if (kind == FolderKind.SENT || kind == FolderKind.DRAFTS || kind == FolderKind.ALL) 0
                else runCatching { f.unreadMessageCount }.getOrDefault(0)
            result += MailFolder(f.fullName, displayName(kind, parts.last()), kind, depth.coerceAtLeast(0), unread)
        }
        return result.sortedWith(compareBy<MailFolder>({ it.kind.ordinal }, { it.path.lowercase() }))
    }

    /** Finner eller lager en mappe (brukes for søppelpost når serveren ikke har en). */
    fun ensureFolder(name: String): String {
        val s = connected()
        val sep = runCatching { s.defaultFolder.separator }.getOrDefault('/')
        val inboxSep = runCatching { s.getFolder("INBOX").separator }.getOrDefault('/')
        val path = if (inboxSep == '.') "INBOX.$name" else name
        val f = s.getFolder(path)
        if (!f.exists()) f.create(Folder.HOLDS_MESSAGES)
        runCatching { f.isSubscribed = true }
        if (sep == '\u0000') return path
        return path
    }

    // MARK: - Liste

    private fun profile() = FetchProfile().apply {
        add(FetchProfile.Item.ENVELOPE)
        add(FetchProfile.Item.FLAGS)
        add(FetchProfile.Item.CONTENT_INFO)
        add(UIDFolder.FetchProfileItem.UID)
        HEADERS.forEach { add(it) }
    }

    /** Henter `count` e-poster, nyeste først, etter at de `offset` nyeste er hoppet over. Andre verdi: finnes det flere? */
    fun messages(path: String, offset: Int, count: Int): Pair<List<MessageSummary>, Boolean> {
        val f = folder(path)
        val total = f.messageCount
        val end = total - offset
        if (end < 1) return emptyList<MessageSummary>() to false
        val start = maxOf(1, end - count + 1)
        val msgs = f.getMessages(start, end)
        f.fetch(msgs, profile())
        return msgs.reversed().mapNotNull { runCatching { summarize(f, it as IMAPMessage) }.getOrNull() } to (start > 1)
    }

    fun search(path: String, query: String): List<MessageSummary> {
        val f = folder(path)
        val term = OrTerm(arrayOf<SearchTerm>(SubjectTerm(query), FromStringTerm(query), BodyTerm(query)))
        val found = f.search(term).takeLast(150).toTypedArray()
        f.fetch(found, profile())
        return found.reversed().mapNotNull { runCatching { summarize(f, it as IMAPMessage) }.getOrNull() }
    }

    fun uidsForMessageIds(path: String, ids: List<String>): List<Long> {
        val f = folder(path)
        return ids.filter { it.isNotBlank() }.flatMap { id ->
            f.search(HeaderTerm("Message-ID", id)).map { f.getUID(it) }
        }
    }

    private fun summarize(f: IMAPFolder, m: IMAPMessage): MessageSummary {
        val from = m.from?.firstOrNull() as? InternetAddress
        val flags = m.flags
        val ct = runCatching { m.contentType?.lowercase() }.getOrNull() ?: ""
        fun header(name: String) = runCatching { m.getHeader(name) }.getOrNull()
        val spamFlag = header("X-Spam-Flag")?.any { it.trim().equals("yes", true) } == true ||
            header("X-Spam-Status")?.any { it.trim().startsWith("yes", true) } == true
        val bulk = header("List-Unsubscribe") != null ||
            header("Precedence")?.any { it.contains("bulk", true) || it.contains("list", true) } == true
        return MessageSummary(
            uid = f.getUID(m),
            fromName = from?.personal ?: "",
            fromAddress = from?.address?.lowercase() ?: "",
            subject = runCatching { m.subject }.getOrNull()?.trim().orEmpty().ifBlank { "(uten emne)" },
            date = (m.receivedDate ?: m.sentDate)?.time ?: 0L,
            seen = flags.contains(Flags.Flag.SEEN),
            flagged = flags.contains(Flags.Flag.FLAGGED),
            answered = flags.contains(Flags.Flag.ANSWERED),
            hasAttachments = ct.startsWith("multipart/mixed"),
            toAddresses = runCatching { m.getRecipients(Message.RecipientType.TO) }.getOrNull()
                ?.mapNotNull { (it as? InternetAddress)?.address?.lowercase() } ?: emptyList(),
            replyTo = (runCatching { m.replyTo }.getOrNull()?.firstOrNull() as? InternetAddress)?.address?.lowercase() ?: "",
            authResults = header("Authentication-Results")?.joinToString(" ") ?: "",
            serverSaysSpam = spamFlag,
            isBulk = bulk,
            messageId = runCatching { m.messageID }.getOrNull() ?: "",
        )
    }

    // MARK: - Lese

    fun body(path: String, uid: Long): MessageBody {
        val f = folder(path)
        val m = f.getMessageByUID(uid) as? MimeMessage ?: throw MessagingException("E-posten finnes ikke lenger.")
        val acc = Collected()
        walk(m, acc)
        runCatching { m.setFlag(Flags.Flag.SEEN, true) }
        var html = acc.html
        if (html != null && acc.inline.isNotEmpty()) {
            html = Regex("cid:([^\"'\\s>)]+)", RegexOption.IGNORE_CASE).replace(html) { mr ->
                val img = acc.inline[mr.groupValues[1]]
                if (img != null) "data:${img.first};base64," + Base64.encodeToString(img.second, Base64.NO_WRAP) else mr.value
            }
        }
        fun addresses(type: Message.RecipientType) = runCatching { m.getRecipients(type) }.getOrNull()
            ?.joinToString(", ") { a -> (a as? InternetAddress)?.let { it.personal?.let { p -> "$p <${it.address}>" } ?: it.address } ?: a.toString() } ?: ""
        return MessageBody(
            uid = uid,
            text = acc.text ?: "",
            html = html,
            attachments = acc.attachments,
            to = addresses(Message.RecipientType.TO),
            cc = addresses(Message.RecipientType.CC),
            messageId = m.messageID ?: "",
            references = m.getHeader("References", " ") ?: "",
        )
    }

    private class Collected {
        var text: String? = null
        var html: String? = null
        val attachments = mutableListOf<Attachment>()
        val inline = HashMap<String, Pair<String, ByteArray>>()
    }

    private fun walk(p: Part, acc: Collected) {
        val disposition = runCatching { p.disposition?.lowercase() }.getOrNull()
        val fileName = runCatching { p.fileName?.let { MimeUtility.decodeText(it) } }.getOrNull()
        val mime = runCatching { p.contentType.substringBefore(';').trim().lowercase() }.getOrNull() ?: "application/octet-stream"
        when {
            p.isMimeType("multipart/*") -> {
                val mp = p.content as Multipart
                for (i in 0 until mp.count) walk(mp.getBodyPart(i), acc)
            }
            p.isMimeType("message/rfc822") ->
                acc.attachments += Attachment(fileName ?: "videresendt-epost.eml", "message/rfc822", bytes(p))
            p is MimeBodyPart && p.contentID != null && mime.startsWith("image/") && disposition != "attachment" ->
                acc.inline[p.contentID.trim('<', '>', ' ')] = mime to bytes(p)
            disposition == "attachment" || (fileName != null && !p.isMimeType("text/plain") && !p.isMimeType("text/html")) ->
                acc.attachments += Attachment(fileName ?: "vedlegg", mime, bytes(p))
            p.isMimeType("text/html") && acc.html == null -> acc.html = text(p)
            p.isMimeType("text/plain") && acc.text == null -> acc.text = text(p)
            p.isMimeType("text/calendar") -> acc.attachments += Attachment(fileName ?: "invitasjon.ics", mime, bytes(p))
            p.isMimeType("text/*") -> {}
            else -> acc.attachments += Attachment(fileName ?: "vedlegg", mime, bytes(p))
        }
    }

    private fun bytes(p: Part): ByteArray = p.inputStream.use { it.readBytes() }

    private fun text(p: Part): String =
        runCatching { p.content as? String }.getOrNull() ?: String(bytes(p), Charsets.UTF_8)

    // MARK: - Handlinger

    private fun byUid(f: IMAPFolder, uids: List<Long>) = f.getMessagesByUID(uids.toLongArray()).filterNotNull().toTypedArray()

    fun setFlag(path: String, uids: List<Long>, flag: Flags.Flag, on: Boolean) {
        val f = folder(path)
        val ms = byUid(f, uids)
        if (ms.isNotEmpty()) f.setFlags(ms, Flags(flag), on)
    }

    fun move(path: String, uids: List<Long>, dest: String) {
        if (path == dest) return
        val f = folder(path)
        val ms = byUid(f, uids)
        if (ms.isEmpty()) return
        val target = connected().getFolder(dest)
        if (connected().hasCapability("MOVE")) {
            f.moveMessages(ms, target)
        } else {
            f.copyMessages(ms, target)
            f.setFlags(ms, Flags(Flags.Flag.DELETED), true)
            f.expunge(ms)
        }
    }

    /** Slett: flytt til papirkurven, eller slett for godt hvis den allerede ligger der. */
    fun delete(path: String, uids: List<Long>, trash: String?) {
        if (trash != null && trash != path) return move(path, uids, trash)
        val f = folder(path)
        val ms = byUid(f, uids)
        if (ms.isEmpty()) return
        f.setFlags(ms, Flags(Flags.Flag.DELETED), true)
        f.expunge(ms)
    }

    // MARK: - Sende

    fun testSmtp() {
        val t = session.getTransport("smtp")
        t.connect(account.smtpHost, account.smtpPort, account.username, password)
        t.close()
    }

    fun send(d: Draft, sentFolder: String?) {
        val msg = MimeMessage(session)
        msg.setFrom(InternetAddress(account.email, account.name.ifBlank { null }, "UTF-8"))
        msg.setRecipients(Message.RecipientType.TO, InternetAddress.parse(d.to.replace(';', ','), false))
        if (d.cc.isNotBlank()) msg.setRecipients(Message.RecipientType.CC, InternetAddress.parse(d.cc.replace(';', ','), false))
        msg.setSubject(d.subject, "UTF-8")
        msg.sentDate = Date()
        d.inReplyTo?.takeIf { it.isNotBlank() }?.let { msg.setHeader("In-Reply-To", it) }
        d.references?.takeIf { it.isNotBlank() }?.let { msg.setHeader("References", it) }
        if (d.attachments.isEmpty()) {
            msg.setText(d.body, "UTF-8")
        } else {
            val mp = MimeMultipart("mixed")
            mp.addBodyPart(MimeBodyPart().apply { setText(d.body, "UTF-8") })
            for (a in d.attachments) {
                mp.addBodyPart(MimeBodyPart().apply {
                    dataHandler = javax.activation.DataHandler(ByteArrayDataSource(a.data, a.mime))
                    fileName = MimeUtility.encodeText(a.name, "UTF-8", null)
                    disposition = Part.ATTACHMENT
                })
            }
            msg.setContent(mp)
        }
        msg.saveChanges()
        val t = session.getTransport("smtp")
        t.connect(account.smtpHost, account.smtpPort, account.username, password)
        try {
            t.sendMessage(msg, msg.allRecipients)
        } finally {
            runCatching { t.close() }
        }
        if (!account.savesSentItself && sentFolder != null) {
            runCatching {
                msg.setFlag(Flags.Flag.SEEN, true)
                connected().getFolder(sentFolder).appendMessages(arrayOf(msg))
            }
        }
        d.answering?.let { (path, uid) -> runCatching { setFlag(path, listOf(uid), Flags.Flag.ANSWERED, true) } }
    }

    companion object {
        val HEADERS = listOf(
            "Authentication-Results", "List-Unsubscribe", "Precedence", "X-Spam-Flag", "X-Spam-Status",
        )

        fun kindOf(path: String, attrs: List<String>): FolderKind {
            if (path.equals("INBOX", true)) return FolderKind.INBOX
            when {
                "\\drafts" in attrs -> return FolderKind.DRAFTS
                "\\sent" in attrs -> return FolderKind.SENT
                "\\junk" in attrs -> return FolderKind.JUNK
                "\\trash" in attrs -> return FolderKind.TRASH
                "\\archive" in attrs -> return FolderKind.ARCHIVE
                "\\all" in attrs -> return FolderKind.ALL
                "\\flagged" in attrs -> return FolderKind.FLAGGED
            }
            val n = path.substringAfterLast('/').substringAfterLast('.').lowercase()
            return when (n) {
                "drafts", "draft", "utkast", "kladd" -> FolderKind.DRAFTS
                "sent", "sendt", "sent items", "sent messages", "sent mail", "sendte elementer" -> FolderKind.SENT
                "junk", "spam", "søppelpost", "junk e-mail", "junk email", "uønsket e-post" -> FolderKind.JUNK
                "trash", "deleted", "deleted items", "deleted messages", "papirkurv", "slettede elementer", "slettet" -> FolderKind.TRASH
                "archive", "arkiv" -> FolderKind.ARCHIVE
                else -> FolderKind.OTHER
            }
        }

        fun displayName(kind: FolderKind, raw: String) = when (kind) {
            FolderKind.INBOX -> "Innboks"
            FolderKind.DRAFTS -> "Utkast"
            FolderKind.SENT -> "Sendt"
            FolderKind.FLAGGED -> "Stjernemerket"
            FolderKind.ARCHIVE -> "Arkiv"
            FolderKind.ALL -> "Alle e-poster"
            FolderKind.JUNK -> "Søppelpost"
            FolderKind.TRASH -> "Papirkurv"
            FolderKind.OTHER -> when (raw.lowercase()) {
                "important" -> "Viktig"
                "starred" -> "Stjernemerket"
                else -> raw
            }
        }

        /** Gjør tekniske feil om til noe en vanlig person forstår. */
        fun friendly(e: Throwable): String {
            var c: Throwable? = e
            while (c != null) {
                when (c) {
                    is AuthenticationFailedException ->
                        return "Feil brukernavn eller passord. For Gmail må du bruke et app-passord, ikke det vanlige passordet."
                    is java.net.UnknownHostException -> return "Fant ikke serveren. Sjekk servernavnet og at telefonen er på nett."
                    is java.net.SocketTimeoutException -> return "Serveren svarte ikke i tide. Prøv igjen."
                    is java.net.ConnectException -> return "Fikk ikke kontakt med serveren. Sjekk servernavn og port."
                    is javax.net.ssl.SSLException -> return "Den sikre tilkoblingen feilet (sertifikatet stemmer ikke). Sjekk servernavnet."
                    is javax.mail.internet.AddressException -> return "En av mottakeradressene er ikke gyldig."
                }
                c = c.cause
            }
            return e.message?.takeIf { it.isNotBlank() } ?: "Noe gikk galt."
        }
    }
}
