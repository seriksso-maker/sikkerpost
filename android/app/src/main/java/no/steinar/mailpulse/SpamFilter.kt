package no.steinar.mailpulse

import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.ln

data class SpamVerdict(val isSpam: Boolean, val score: Double, val reason: String)

enum class AuthStatus { PASS, FAIL, NONE }

/** Enkle sikkerhetssjekker av avsenderen, samme prinsipp som i Mac-appen. */
object Safety {
    fun domain(address: String) = address.substringAfter('@', "").lowercase()

    fun orgDomain(domain: String) = domain.split('.').takeLast(2).joinToString(".")

    fun sameOrganization(a: String, b: String) = a.isNotEmpty() && b.isNotEmpty() && orgDomain(a) == orgDomain(b)

    fun authStatus(header: String, domain: String): AuthStatus {
        val s = header.lowercase()
        if (s.isBlank()) return AuthStatus.NONE
        if ("dmarc=fail" in s) return AuthStatus.FAIL
        if ("dmarc=pass" in s) return AuthStatus.PASS
        if ("dkim=pass" in s && domain.isNotEmpty()) {
            val d = Regex("header\\.(?:d|i)=@?([a-z0-9.-]+)").findAll(s).map { it.groupValues[1] }
            if (d.any { sameOrganization(it, domain) }) return AuthStatus.PASS
        }
        if ("spf=fail" in s && "dkim=pass" !in s) return AuthStatus.FAIL
        return AuthStatus.NONE
    }

    private val urgent = listOf(
        "haster", "umiddelbart", "siste varsel", "konto stengt", "kontoen din", "bekreft", "verifiser",
        "suspendert", "sperret", "passord", "urgent", "verify", "suspended", "password", "action required",
        "gevinst", "vunnet", "winner", "bitcoin",
    )

    fun looksUrgent(subject: String): Boolean {
        val s = subject.lowercase()
        return urgent.any { it in s }
    }

    private val emailRegex = Regex("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}")
    fun emailAddresses(text: String) = emailRegex.findAll(text).map { it.value.lowercase() }.toList()

    /** Advarsler som vises over e-posten. */
    fun warnings(m: MessageSummary, known: Set<String>): List<String> {
        val out = mutableListOf<String>()
        val domain = domain(m.fromAddress)
        if (authStatus(m.authResults, domain) == AuthStatus.FAIL) out += "Avsenderadressen kan være forfalsket (serveren kunne ikke bekrefte den)."
        if (m.replyTo.isNotEmpty() && !sameOrganization(domain(m.replyTo), domain)) out += "Svar går til en annen adresse enn avsenderen: ${m.replyTo}"
        if (emailAddresses(m.fromName).any { it != m.fromAddress }) out += "Navnet inneholder en annen e-postadresse enn den e-posten faktisk kom fra."
        if (looksUrgent(m.subject) && m.fromAddress !in known) out += "Emnet prøver å skape hastverk. Vær forsiktig med lenker."
        return out
    }
}

/**
 * Lokalt, selvlærende spamfilter (Bayes, som i Mac-appen). Alt skjer på telefonen.
 * Det som lagres er bare tellere, og ordene lagres som sjekksummer, så ingen kan lese e-posten ut av fila.
 */
class SpamFilter(private val file: File, private val prefs: Prefs) {
    enum class Strength(val label: String, val threshold: Double) {
        CAREFUL("Forsiktig", 0.97), NORMAL("Normal", 0.9), STRICT("Streng", 0.75)
    }

    private val autoState = mutableStateOf(prefs.bool("spam.auto.v1", true))
    var autoMove: Boolean
        get() = autoState.value
        set(v) { autoState.value = v; prefs.setBool("spam.auto.v1", v) }

    private val strengthState = mutableStateOf(Strength.entries.getOrElse(prefs.int("spam.level.v1", 1)) { Strength.NORMAL })
    var strength: Strength
        get() = strengthState.value
        set(v) { strengthState.value = v; prefs.setInt("spam.level.v1", v.ordinal) }

    val spamCount = mutableIntStateOf(0)
    val hamCount = mutableIntStateOf(0)

    private val tokens = HashMap<String, IntArray>()
    private val trained = HashMap<String, Boolean>()
    private val bootstrapped = HashSet<String>()
    private val watermark = HashMap<String, Long>()

    val isTrained get() = spamCount.intValue >= MIN && hamCount.intValue >= MIN

    init { load() }

    // MARK: - Vurdere

    @Synchronized
    fun verdict(m: MessageSummary, known: Set<String>): SpamVerdict {
        val address = m.fromAddress
        if (address in known) return SpamVerdict(false, 0.0, "Du har sendt e-post til avsenderen før.")
        if (address in prefs.strings("spam.allowed.v1")) return SpamVerdict(false, 0.0, "Du har sagt at avsenderen ikke er spam.")
        if (address in prefs.strings("spam.blocked.v1")) return SpamVerdict(true, 1.0, "Du har merket e-post fra $address som spam før.")

        val score = probability(tokensFor(m))
        if (score != null && score >= strength.threshold) {
            return SpamVerdict(true, score, "Ligner e-post du har merket som spam (${(score * 100).toInt()} % sikker).")
        }
        val domain = Safety.domain(address)
        if (Safety.authStatus(m.authResults, domain) == AuthStatus.FAIL) {
            val warnings = Safety.warnings(m, known).size
            if (warnings >= 2 || (score ?: 0.5) >= 0.6 || (m.serverSaysSpam && strength != Strength.CAREFUL)) {
                return SpamVerdict(true, maxOf(score ?: 0.0, 0.9), "Avsenderen ser forfalsket ut.")
            }
        }
        if (m.serverSaysSpam && strength != Strength.CAREFUL && (score ?: 0.5) >= 0.4) {
            return SpamVerdict(true, maxOf(score ?: 0.0, 0.8), "E-postserveren har merket den som spam.")
        }
        return SpamVerdict(false, score ?: 0.0, "")
    }

    private fun probability(words: Set<String>): Double? {
        if (!isTrained) return null
        val sc = spamCount.intValue.toDouble()
        val hc = hamCount.intValue.toDouble()
        val fs = mutableListOf<Double>()
        for (w in words) {
            val c = tokens[key(w)] ?: continue
            val sf = c[0] / sc
            val hf = c[1] / hc
            if (sf + hf <= 0) continue
            val p = sf / (sf + hf)
            val n = (c[0] + c[1]).toDouble()
            val f = (0.45 * 0.5 + n * p) / (0.45 + n)
            if (abs(f - 0.5) >= 0.1) fs += f.coerceIn(0.01, 0.99)
        }
        if (fs.isEmpty()) return 0.5
        val strongest = fs.sortedByDescending { abs(it - 0.5) }.take(150)
        var lnSpam = 0.0
        var lnHam = 0.0
        for (f in strongest) {
            lnSpam += ln(1 - f)
            lnHam += ln(f)
        }
        val n = strongest.size
        val s = 1 - chi2Q(-2 * lnSpam, 2 * n)
        val h = 1 - chi2Q(-2 * lnHam, 2 * n)
        return (s - h + 1) / 2
    }

    private fun chi2Q(x2: Double, v: Int): Double {
        if (v < 2) return 1.0
        val m = x2 / 2
        var term = exp(-m)
        var sum = term
        for (i in 1 until v / 2) {
            term *= m / i
            sum += term
        }
        return minOf(sum, 1.0)
    }

    // MARK: - Lære

    @Synchronized
    fun learn(list: List<MessageSummary>, spam: Boolean, rememberSender: Boolean) {
        if (list.isEmpty()) return
        var allowed = prefs.strings("spam.allowed.v1")
        var blocked = prefs.strings("spam.blocked.v1")
        for (m in list) {
            learnTokens(tokensFor(m), trainingId(m), spam)
            if (!rememberSender || !m.fromAddress.contains('@')) continue
            if (spam) { blocked = blocked + m.fromAddress; allowed = allowed - m.fromAddress }
            else { allowed = allowed + m.fromAddress; blocked = blocked - m.fromAddress }
        }
        if (rememberSender) {
            prefs.setStrings("spam.allowed.v1", allowed)
            prefs.setStrings("spam.blocked.v1", blocked)
        }
        save()
    }

    private fun learnTokens(words: Set<String>, id: String, spam: Boolean) {
        val before = trained[id]
        if (before == spam) return
        if (before != null) {
            // Rett opp en tidligere feil: trekk fra det som ble lært.
            for (w in words) tokens[key(w)]?.let { c -> if (before) c[0] = maxOf(0, c[0] - 1) else c[1] = maxOf(0, c[1] - 1) }
            if (before) spamCount.intValue = maxOf(0, spamCount.intValue - 1) else hamCount.intValue = maxOf(0, hamCount.intValue - 1)
        }
        for (w in words) {
            val c = tokens.getOrPut(key(w)) { IntArray(2) }
            if (spam) c[0]++ else c[1]++
        }
        if (spam) spamCount.intValue++ else hamCount.intValue++
        trained[id] = spam
    }

    @Synchronized fun isBootstrapped(account: String) = account in bootstrapped
    @Synchronized fun markBootstrapped(account: String) { bootstrapped += account; save() }
    @Synchronized fun watermark(account: String) = watermark[account]
    @Synchronized fun setWatermark(account: String, uid: Long) { watermark[account] = uid; save() }

    @Synchronized
    fun reset() {
        tokens.clear(); trained.clear(); bootstrapped.clear(); watermark.clear()
        spamCount.intValue = 0; hamCount.intValue = 0
        prefs.setStrings("spam.allowed.v1", emptySet()); prefs.setStrings("spam.blocked.v1", emptySet())
        save()
    }

    // MARK: - Lagring

    private fun load() {
        runCatching {
            if (!file.exists()) return
            val o = JSONObject(file.readText())
            spamCount.intValue = o.optInt("spam")
            hamCount.intValue = o.optInt("ham")
            o.optJSONObject("tokens")?.let { t -> t.keys().forEach { k -> val a = t.getJSONArray(k); tokens[k] = intArrayOf(a.getInt(0), a.getInt(1)) } }
            o.optJSONObject("trained")?.let { t -> t.keys().forEach { k -> trained[k] = t.getBoolean(k) } }
            o.optJSONArray("boot")?.let { b -> for (i in 0 until b.length()) bootstrapped += b.getString(i) }
            o.optJSONObject("mark")?.let { t -> t.keys().forEach { k -> watermark[k] = t.getLong(k) } }
        }
    }

    private fun save() {
        val o = JSONObject()
        o.put("spam", spamCount.intValue).put("ham", hamCount.intValue)
        o.put("tokens", JSONObject().also { t -> tokens.forEach { (k, v) -> if (v[0] + v[1] > 0) t.put(k, JSONArray().put(v[0]).put(v[1])) } })
        o.put("trained", JSONObject().also { t -> trained.forEach { (k, v) -> t.put(k, v) } })
        o.put("boot", JSONArray(bootstrapped.toList()))
        o.put("mark", JSONObject().also { t -> watermark.forEach { (k, v) -> t.put(k, v) } })
        val tmp = File(file.parentFile, file.name + ".tmp")
        tmp.writeText(o.toString())
        tmp.renameTo(file)
    }

    companion object {
        const val MIN = 10

        private fun sha(s: String): String {
            val d = MessageDigest.getInstance("SHA-256").digest(s.toByteArray(Charsets.UTF_8))
            return d.take(12).joinToString("") { "%02x".format(it) }
        }

        fun key(word: String) = sha(word)

        fun trainingId(m: MessageSummary) = sha(m.messageId.ifBlank { "${m.fromAddress}|${m.subject}|${m.date}" })

        private fun words(text: String): List<String> =
            text.lowercase().split(Regex("[^\\p{L}\\p{N}]+")).filter { it.length in 2..30 }

        fun tokensFor(m: MessageSummary): Set<String> {
            val t = HashSet<String>()
            val address = m.fromAddress
            val domain = Safety.domain(address)
            if ('@' in address) t += "a:$address"
            if (domain.isNotEmpty()) {
                t += "d:$domain"
                t += "o:" + Safety.orgDomain(domain)
                t += "tld:" + domain.substringAfterLast('.')
            }
            words(m.fromName).forEach { t += "n:$it" }
            val subject = if (m.subject == "(uten emne)") "" else m.subject
            words(subject).forEach { t += "s:$it" }
            t += when (Safety.authStatus(m.authResults, domain)) {
                AuthStatus.PASS -> "auth:pass"
                AuthStatus.FAIL -> "auth:fail"
                AuthStatus.NONE -> "auth:none"
            }
            if (subject.isEmpty()) t += "m:noemne"
            if (Safety.looksUrgent(subject)) t += "m:haster"
            val letters = subject.filter { it.isLetter() }
            if (letters.length >= 8 && letters == letters.uppercase()) t += "m:storebokstaver"
            if (subject.count { it == '!' } >= 2) t += "m:utrop"
            if (subject.codePoints().anyMatch { it in 0x1F300..0x1FAFF || it in 0x2600..0x27BF }) t += "m:emoji"
            if (m.replyTo.contains('@') && !Safety.sameOrganization(Safety.domain(m.replyTo), domain)) t += "m:svarannet"
            if (Safety.emailAddresses(m.fromName).any { it != address }) t += "m:navnadresse"
            if (m.serverSaysSpam) t += "m:serverspam"
            if (m.isBulk) t += "m:nyhetsbrev"
            if (m.toAddresses.isEmpty()) t += "m:skjultmottaker"
            return t
        }
    }
}
