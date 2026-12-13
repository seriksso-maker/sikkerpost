package no.steinar.mailpulse

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONArray
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Passord krypteres med en nøkkel som ligger i telefonens maskinvarebaserte nøkkellager (Android Keystore).
 * Nøkkelen kan ikke hentes ut av telefonen, og passordene tas aldri med i sikkerhetskopier.
 */
object Secrets {
    private const val ALIAS = "mailpulse-passord"

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return gen.generateKey()
    }

    fun encrypt(plain: String): String {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key())
        val out = c.iv + c.doFinal(plain.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(out, Base64.NO_WRAP)
    }

    fun decrypt(stored: String): String? = runCatching {
        val all = Base64.decode(stored, Base64.NO_WRAP)
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, all, 0, 12))
        String(c.doFinal(all, 12, all.size - 12), Charsets.UTF_8)
    }.getOrNull()
}

class Prefs(context: Context) {
    private val p = context.getSharedPreferences("mailpulse", Context.MODE_PRIVATE)

    fun accounts(): List<Account> = runCatching {
        val arr = JSONArray(p.getString("accounts.v1", "[]"))
        (0 until arr.length()).map { Account.fromJson(arr.getJSONObject(it)) }
    }.getOrDefault(emptyList())

    fun saveAccounts(list: List<Account>) {
        p.edit().putString("accounts.v1", JSONArray(list.map { it.toJson() }).toString()).apply()
    }

    fun password(email: String): String? = p.getString("pw.$email", null)?.let { Secrets.decrypt(it) }
    fun setPassword(email: String, password: String) = p.edit().putString("pw.$email", Secrets.encrypt(password)).apply()
    fun removePassword(email: String) = p.edit().remove("pw.$email").apply()

    var activeEmail: String?
        get() = p.getString("active.v1", null)
        set(v) = p.edit().putString("active.v1", v).apply()

    fun bool(key: String, default: Boolean) = p.getBoolean(key, default)
    fun setBool(key: String, value: Boolean) = p.edit().putBoolean(key, value).apply()
    fun int(key: String, default: Int) = p.getInt(key, default)
    fun setInt(key: String, value: Int) = p.edit().putInt(key, value).apply()
    fun strings(key: String): Set<String> = p.getStringSet(key, emptySet())?.toSet() ?: emptySet()
    fun setStrings(key: String, value: Set<String>) = p.edit().putStringSet(key, HashSet(value)).apply()
}
