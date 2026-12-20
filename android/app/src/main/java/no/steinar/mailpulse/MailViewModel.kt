package no.steinar.mailpulse

import android.app.Application
import android.text.Html
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Locale
import javax.mail.Flags

sealed interface Screen {
    data object Mailbox : Screen
    data object Setup : Screen
    data object Settings : Screen
    data class Help(val page: String) : Screen
    data class Read(val message: MessageSummary, val folder: String) : Screen
    data class Compose(val draft: Draft) : Screen
}

class Snack(val text: String, val actionLabel: String? = null, val action: (() -> Unit)? = null)

class MailViewModel(app: Application) : AndroidViewModel(app) {
    val prefs = Prefs(app)
    val spam = SpamFilter(File(app.filesDir, "spamfilter.json"), prefs)

    var accounts by mutableStateOf(prefs.accounts())
        private set
    var active by mutableStateOf(accounts.firstOrNull { it.email == prefs.activeEmail } ?: accounts.firstOrNull())
        private set
    var folders by mutableStateOf<List<MailFolder>>(emptyList())
        private set
    var folder by mutableStateOf("INBOX")
        private set
    val messages = mutableStateListOf<MessageSummary>()
    var hasMore by mutableStateOf(false)
        private set
    var loading by mutableStateOf(false)
        private set
    var loadingMore by mutableStateOf(false)
        private set
    var error by mutableStateOf<String?>(null)
    var snack by mutableStateOf<Snack?>(null)
    var searchActive by mutableStateOf(false)
    var searchResults by mutableStateOf<List<MessageSummary>?>(null)
        private set
    var updateAvailable by mutableStateOf<Int?>(null)
        private set

    // Lesing
    var body by mutableStateOf<MessageBody?>(null)
        private set
    var bodyError by mutableStateOf<String?>(null)
        private set

    // Innstillinger
    private val imagesState = mutableStateOf(prefs.bool("images.always.v1", false))
    var alwaysLoadImages: Boolean
        get() = imagesState.value
        set(v) { imagesState.value = v; prefs.setBool("images.always.v1", v) }
    private val imageSendersState = mutableStateOf(prefs.strings("images.senders.v1"))
    fun imagesAllowed(sender: String) = alwaysLoadImages || sender in imageSendersState.value
    fun allowImages(sender: String) {
        imageSendersState.value = imageSendersState.value + sender
        prefs.setStrings("images.senders.v1", imageSendersState.value)
    }

    val stack = mutableStateListOf<Screen>(if (accounts.isEmpty()) Screen.Setup else Screen.Mailbox)
    val screen get() = stack.last()

    private val clients = HashMap<String, MailClient>()
    private var loadJob: Job? = null

    val currentFolder get() = folders.firstOrNull { it.path == folder }
    val folderTitle get() = currentFolder?.name ?: if (folder == "INBOX") "Innboks" else folder
    private fun pathOf(kind: FolderKind) = folders.firstOrNull { it.kind == kind }?.path
    val known: Set<String> get() = prefs.strings("known.v1")

    init {
        if (active != null) refresh(full = true)
        checkForUpdate()
    }

    private fun client(a: Account) = clients.getOrPut(a.email) { MailClient(a, prefs.password(a.email) ?: "") }

    // MARK: - Navigasjon

    fun push(s: Screen) { stack.add(s) }
    fun back(): Boolean {
        if (stack.size <= 1) return false
        stack.removeAt(stack.lastIndex)
        return true
    }

    // MARK: - Kontoer

    fun addAccount(account: Account, password: String, onResult: (String?) -> Unit) {
        viewModelScope.launch {
            val c = MailClient(account, password)
            val problem = runCatching {
                c.run { testLogin() }
                c.run { testSmtp() }
            }.exceptionOrNull()
            if (problem != null) {
                c.close()
                onResult(MailClient.friendly(problem))
                return@launch
            }
            prefs.setPassword(account.email, password)
            accounts = accounts.filter { it.email != account.email } + account
            prefs.saveAccounts(accounts)
            clients.remove(account.email)?.close()
            clients[account.email] = c
            onResult(null)
            stack.clear()
            stack.add(Screen.Mailbox)
            switchAccount(account.email)
        }
    }

    fun removeAccount(email: String) {
        clients.remove(email)?.let { c -> viewModelScope.launch(Dispatchers.IO) { c.close() } }
        prefs.removePassword(email)
        accounts = accounts.filter { it.email != email }
        prefs.saveAccounts(accounts)
        if (active?.email == email) {
            active = accounts.firstOrNull()
            prefs.activeEmail = active?.email
            messages.clear(); folders = emptyList(); folder = "INBOX"
            if (active != null) refresh(full = true) else { stack.clear(); stack.add(Screen.Setup) }
        }
    }

    fun switchAccount(email: String) {
        val a = accounts.firstOrNull { it.email == email } ?: return
        active = a
        prefs.activeEmail = email
        folders = emptyList()
        folder = "INBOX"
        messages.clear()
        searchResults = null
        refresh(full = true)
    }

    // MARK: - Mapper og liste

    fun selectFolder(path: String) {
        if (path == folder && messages.isNotEmpty()) return
        folder = path
        messages.clear()
        searchResults = null
        searchActive = false
        refresh(full = false)
    }

    fun refresh(full: Boolean = true) {
        val a = active ?: return
        loadJob?.cancel()
        loadJob = viewModelScope.launch {
            loading = true
            error = null
            try {
                val c = client(a)
                if (full || folders.isEmpty()) folders = c.run { folders() }
                val path = folder
                val (list, more) = c.run { messages(path, 0, PAGE) }
                if (a != active || path != folder) return@launch
                messages.clear()
                messages.addAll(list)
                hasMore = more
                if (path == "INBOX" || currentFolder?.kind == FolderKind.INBOX) checkSpam(a, list)
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Throwable) {
                error = MailClient.friendly(e)
            } finally {
                loading = false
            }
        }
    }

    fun loadMore() {
        val a = active ?: return
        if (loadingMore || !hasMore || loading) return
        viewModelScope.launch {
            loadingMore = true
            try {
                val path = folder
                val (list, more) = client(a).run { messages(path, messages.size, PAGE) }
                if (path != folder) return@launch
                val have = messages.map { it.uid }.toHashSet()
                messages.addAll(list.filter { it.uid !in have })
                hasMore = more
            } catch (e: Throwable) {
                error = MailClient.friendly(e)
            } finally {
                loadingMore = false
            }
        }
    }

    fun search(query: String) {
        val a = active ?: return
        if (query.isBlank()) { searchResults = null; return }
        viewModelScope.launch {
            loading = true
            try {
                val path = folder
                searchResults = client(a).run { search(path, query.trim()) }
            } catch (e: Throwable) {
                error = MailClient.friendly(e)
            } finally {
                loading = false
            }
        }
    }

    fun closeSearch() { searchActive = false; searchResults = null }

    private fun refreshFolderCounts() {
        val a = active ?: return
        viewModelScope.launch {
            runCatching { client(a).run { folders() } }.getOrNull()?.let { if (a == active) folders = it }
        }
    }

    // MARK: - Spam

    private suspend fun checkSpam(a: Account, list: List<MessageSummary>) {
        if (list.isEmpty()) return
        val maxUid = list.maxOf { it.uid }
        if (!spam.isBootstrapped(a.email)) {
            bootstrapSpam(a)
            spam.setWatermark(a.email, maxUid)
            return
        }
        val mark = spam.watermark(a.email) ?: run { spam.setWatermark(a.email, maxUid); return }
        if (maxUid <= mark) return
        spam.setWatermark(a.email, maxUid)
        if (!spam.autoMove) return
        val knownNow = known
        val found = list.filter { it.uid > mark && !it.seen && !it.flagged }
            .filter { withContext(Dispatchers.Default) { spam.verdict(it, knownNow) }.isSpam }
        if (found.isEmpty()) return
        val c = client(a)
        val junk = pathOf(FolderKind.JUNK) ?: c.run { ensureFolder("Spam") }
        c.run { move("INBOX", found.map { it.uid }, junk) }
        messages.removeAll { m -> found.any { it.uid == m.uid } }
        refreshFolderCounts()
        val n = found.size
        snack = Snack(if (n == 1) "1 e-post ble flyttet til søppelpost" else "$n e-poster ble flyttet til søppelpost", "Angre") {
            viewModelScope.launch {
                runCatching {
                    val uids = c.run { uidsForMessageIds(junk, found.map { it.messageId }) }
                    c.run { move(junk, uids, "INBOX") }
                    withContext(Dispatchers.IO) { spam.learn(found, spam = false, rememberSender = true) }
                    refresh(full = true)
                }
            }
        }
    }

    /** Første gang: lær av det som ligger i søppelpost, og av lest e-post i innboksen. */
    private suspend fun bootstrapSpam(a: Account) {
        runCatching {
            val c = client(a)
            pathOf(FolderKind.JUNK)?.let { junk ->
                val (j, _) = c.run { messages(junk, 0, 200) }
                withContext(Dispatchers.IO) { spam.learn(j, spam = true, rememberSender = false) }
            }
            val (inbox, _) = c.run { messages("INBOX", 0, 200) }
            withContext(Dispatchers.IO) { spam.learn(inbox.filter { it.seen }, spam = false, rememberSender = false) }
            pathOf(FolderKind.SENT)?.let { sent ->
                val (s, _) = c.run { messages(sent, 0, 200) }
                prefs.setStrings("known.v1", known + s.flatMap { it.toAddresses })
            }
        }
        spam.markBootstrapped(a.email)
    }

    fun markSpam(m: MessageSummary, from: String = folder) {
        val a = active ?: return
        viewModelScope.launch {
            try {
                val c = client(a)
                val junk = pathOf(FolderKind.JUNK) ?: c.run { ensureFolder("Spam") }
                withContext(Dispatchers.IO) { spam.learn(listOf(m), spam = true, rememberSender = true) }
                c.run { move(from, listOf(m.uid), junk) }
                removeLocally(m)
                snack = Snack("Flyttet til søppelpost. Filteret har lært av det.")
                refreshFolderCounts()
            } catch (e: Throwable) { error = MailClient.friendly(e) }
        }
    }

    fun notSpam(m: MessageSummary, from: String = folder) {
        val a = active ?: return
        viewModelScope.launch {
            try {
                withContext(Dispatchers.IO) { spam.learn(listOf(m), spam = false, rememberSender = true) }
                client(a).run { move(from, listOf(m.uid), "INBOX") }
                removeLocally(m)
                snack = Snack("Flyttet til innboksen. E-post fra ${m.fromAddress} regnes ikke som spam.")
                refreshFolderCounts()
            } catch (e: Throwable) { error = MailClient.friendly(e) }
        }
    }

    // MARK: - Lese og handlinger

    fun open(m: MessageSummary) {
        val a = active ?: return
        val path = folder
        body = null
        bodyError = null
        push(Screen.Read(m, path))
        if (!m.seen) replaceLocally(m.copy(seen = true))
        viewModelScope.launch {
            try {
                val b = client(a).run { body(path, m.uid) }
                body = b
                if (!m.seen) refreshFolderCounts()
            } catch (e: Throwable) {
                bodyError = MailClient.friendly(e)
            }
        }
    }

    private fun replaceLocally(m: MessageSummary) {
        val i = messages.indexOfFirst { it.uid == m.uid }
        if (i >= 0) messages[i] = m
        searchResults = searchResults?.map { if (it.uid == m.uid) m else it }
        val top = stack.lastOrNull()
        if (top is Screen.Read && top.message.uid == m.uid) stack[stack.lastIndex] = top.copy(message = m)
    }

    private fun removeLocally(m: MessageSummary) {
        messages.removeAll { it.uid == m.uid }
        searchResults = searchResults?.filter { it.uid != m.uid }
        val top = stack.lastOrNull()
        if (top is Screen.Read && top.message.uid == m.uid) back()
    }

    fun setSeen(m: MessageSummary, seen: Boolean, path: String = folder) = flag(m, path, Flags.Flag.SEEN, seen) { it.copy(seen = seen) }
    fun setFlagged(m: MessageSummary, on: Boolean, path: String = folder) = flag(m, path, Flags.Flag.FLAGGED, on) { it.copy(flagged = on) }

    private fun flag(m: MessageSummary, path: String, flag: Flags.Flag, on: Boolean, change: (MessageSummary) -> MessageSummary) {
        val a = active ?: return
        replaceLocally(change(m))
        viewModelScope.launch {
            try {
                client(a).run { setFlag(path, listOf(m.uid), flag, on) }
                if (flag == Flags.Flag.SEEN) refreshFolderCounts()
            } catch (e: Throwable) {
                replaceLocally(m)
                error = MailClient.friendly(e)
            }
        }
    }

    fun delete(m: MessageSummary, path: String = folder) {
        val a = active ?: return
        val trash = pathOf(FolderKind.TRASH)
        removeLocally(m)
        viewModelScope.launch {
            try {
                client(a).run { delete(path, listOf(m.uid), trash) }
                snack = Snack(if (trash != null && trash != path) "Flyttet til papirkurven" else "Slettet")
                refreshFolderCounts()
            } catch (e: Throwable) {
                error = MailClient.friendly(e)
                refresh(full = false)
            }
        }
    }

    fun archive(m: MessageSummary, path: String = folder) {
        val dest = pathOf(FolderKind.ARCHIVE) ?: pathOf(FolderKind.ALL)?.takeIf { active?.isGmail == true }
        if (dest == null) { snack = Snack("Kontoen har ingen arkivmappe."); return }
        moveTo(m, dest, path, "Arkivert")
    }

    fun moveTo(m: MessageSummary, dest: String, path: String = folder, done: String = "Flyttet") {
        val a = active ?: return
        removeLocally(m)
        viewModelScope.launch {
            try {
                if (dest == pathOf(FolderKind.JUNK)) withContext(Dispatchers.IO) { spam.learn(listOf(m), spam = true, rememberSender = false) }
                if (path == pathOf(FolderKind.JUNK)) withContext(Dispatchers.IO) { spam.learn(listOf(m), spam = false, rememberSender = false) }
                client(a).run { move(path, listOf(m.uid), dest) }
                snack = Snack(done)
                refreshFolderCounts()
            } catch (e: Throwable) {
                error = MailClient.friendly(e)
                refresh(full = false)
            }
        }
    }

    // MARK: - Skrive

    fun compose(to: String = "", subject: String = "", text: String = "") {
        val a = active ?: return
        push(Screen.Compose(Draft(fromEmail = a.email, to = to, subject = subject, body = text)))
    }

    private fun quote(m: MessageSummary, b: MessageBody?): String {
        val text = b?.let { it.text.ifBlank { it.html?.let { h -> Html.fromHtml(h, Html.FROM_HTML_MODE_COMPACT).toString() } ?: "" } } ?: ""
        val date = SimpleDateFormat("d. MMMM yyyy 'kl.' HH:mm", Locale("nb", "NO")).format(m.date)
        val who = if (m.fromName.isNotBlank()) "${m.fromName} <${m.fromAddress}>" else m.fromAddress
        return "\n\n\nDen $date skrev $who:\n" + text.trimEnd().lines().joinToString("\n") { "> $it" }
    }

    private fun prefixed(prefix: String, subject: String): String {
        val s = subject.takeIf { it != "(uten emne)" } ?: ""
        val lower = s.lowercase()
        val already = listOf("re:", "sv:", "vs:", "fw:", "fwd:").any { lower.startsWith(it) } &&
            (prefix == "Re: " && (lower.startsWith("re:") || lower.startsWith("sv:")) || prefix == "Vs: " && (lower.startsWith("vs:") || lower.startsWith("fw")))
        return if (already) s else prefix + s
    }

    fun reply(m: MessageSummary, path: String, all: Boolean) {
        val a = active ?: return
        val b = body?.takeIf { it.uid == m.uid }
        val to = m.replyTo.ifBlank { m.fromAddress }
        var cc = ""
        if (all && b != null) {
            val mine = accounts.map { it.email.lowercase() }.toSet() + to.lowercase()
            cc = Safety.emailAddresses(b.to + ", " + b.cc).distinct().filter { it !in mine }.joinToString(", ")
        }
        val refs = listOfNotNull(b?.references?.takeIf { it.isNotBlank() }, m.messageId.takeIf { it.isNotBlank() }).joinToString(" ")
        push(Screen.Compose(Draft(
            fromEmail = a.email, to = to, cc = cc, subject = prefixed("Re: ", m.subject),
            body = quote(m, b), inReplyTo = m.messageId, references = refs, answering = path to m.uid,
        )))
    }

    fun forward(m: MessageSummary) {
        val a = active ?: return
        val b = body?.takeIf { it.uid == m.uid }
        val atts = b?.attachments?.map { OutAttachment(it.name, it.mime, it.data) } ?: emptyList()
        push(Screen.Compose(Draft(fromEmail = a.email, subject = prefixed("Vs: ", m.subject), body = quote(m, b), attachments = atts)))
    }

    fun send(d: Draft, onResult: (String?) -> Unit) {
        val a = accounts.firstOrNull { it.email == d.fromEmail } ?: active ?: return
        viewModelScope.launch {
            try {
                val sent = if (a == active) pathOf(FolderKind.SENT) else null
                val c = client(a)
                val sentPath = sent ?: if (!a.savesSentItself) runCatching { c.run { folders() } }.getOrNull()
                    ?.firstOrNull { it.kind == FolderKind.SENT }?.path else null
                c.run { send(d, sentPath) }
                prefs.setStrings("known.v1", known + Safety.emailAddresses(d.to + "," + d.cc))
                d.answering?.let { (_, uid) -> messages.firstOrNull { it.uid == uid }?.let { replaceLocally(it.copy(answered = true)) } }
                onResult(null)
                back()
                snack = Snack("E-posten er sendt")
            } catch (e: Throwable) {
                onResult(MailClient.friendly(e))
            }
        }
    }

    // MARK: - Oppdateringer

    private fun checkForUpdate() {
        viewModelScope.launch(Dispatchers.IO) {
            runCatching {
                val conn = URL(VERSION_URL).openConnection() as HttpURLConnection
                conn.connectTimeout = 10000
                conn.readTimeout = 10000
                conn.instanceFollowRedirects = true
                val latest = conn.inputStream.bufferedReader().use { it.readText() }.trim().toInt()
                if (latest > BuildConfig.VERSION_CODE) updateAvailable = latest
            }
        }
    }

    override fun onCleared() {
        val all = clients.values.toList()
        Thread { all.forEach { runCatching { it.close() } } }.start()
    }

    companion object {
        const val PAGE = 50
        const val APK_URL = "https://github.com/seriksso-maker/sikkerpost/releases/download/android-siste/SentIQ-Android.apk"
        const val VERSION_URL = "https://github.com/seriksso-maker/sikkerpost/releases/download/android-siste/versjon.txt"
    }
}
