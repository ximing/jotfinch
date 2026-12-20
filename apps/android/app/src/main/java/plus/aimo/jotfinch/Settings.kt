package plus.aimo.jotfinch

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import org.json.JSONObject
import java.security.KeyStore
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Deliberately separate from 0.1's "sync" preferences. Legacy notes remain local. */
class Settings(context: Context) {
    private val prefs = context.getSharedPreferences("accounts-v2", Context.MODE_PRIVATE)
    val root get() = prefs.getString("root",DEFAULT_ROOT) ?: DEFAULT_ROOT
    val paused get() = prefs.getBoolean("paused",false)
    val configured get() = prefs.contains("account")
    val expired get() = configured && !prefs.contains("session")
    val active get() = configured && !expired && !paused
    val switchPrompt get() = prefs.getBoolean("switch",false)

    private fun key(): SecretKey {
        val alias = "jotfinch-oidc-v2"
        val store = KeyStore.getInstance("AndroidKeyStore").also { it.load(null) }
        (store.getKey(alias,null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance("AES","AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        return generator.generateKey()
    }

    private fun encrypt(text: String, purpose: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE,key())
        cipher.updateAAD(purpose.toByteArray())
        return Base64.getEncoder().encodeToString(cipher.iv + cipher.doFinal(text.toByteArray()))
    }
    private fun decrypt(value: String, purpose: String): String {
        val bytes = Base64.getDecoder().decode(value)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE,key(),GCMParameterSpec(128,bytes,0,12))
        cipher.updateAAD(purpose.toByteArray())
        return String(cipher.doFinal(bytes,12,bytes.size-12),Charsets.UTF_8)
    }

    @Synchronized fun begin(server: String): LoginAttempt {
        val login = LoginAttempt(server)
        check(prefs.edit().putString("login",encrypt(login.encode(),"login")).commit())
        return login
    }

    @Synchronized fun consume(callback: String): Pair<LoginAttempt,String>? {
        val pending = prefs.getString("login",null) ?: return null
        val attempt = LoginAttempt.decode(decrypt(pending,"login"))
        val code = attempt.validatedCode(callback) ?: return null
        // Remove before sending so duplicate intents cannot race a second exchange.
        check(prefs.edit().remove("login").commit())
        return attempt to code
    }

    fun account(): Account? {
        val value = prefs.getString("account",null) ?: return null
        val obj = JSONObject(value)
        return Account.parse(obj.getString("root"),obj)
    }

    @Synchronized fun session(user: Account): Session? {
        val value = prefs.getString("session",null) ?: return null
        return runCatching { Session(user,decrypt(value,"session/"+user.scope)) }.getOrNull()
    }

    @Synchronized fun activate(session: Session) {
        val user=session.account
        val payload=encrypt(session.token,"session/"+user.scope)
        check(prefs.edit().clear().putString("account",user.json().toString()).putString("root",user.root)
            .putString("session",payload).commit())
    }
    @Synchronized fun signOut() {
        val endpoint = root
        check(prefs.edit().clear().putString("root",endpoint).putBoolean("switch",true).commit())
    }
    @Synchronized fun expire() { prefs.edit().remove("session").apply() }
    fun pause(value:Boolean) { prefs.edit().putBoolean("paused",value).apply() }
}
