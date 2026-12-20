package plus.aimo.jotfinch

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.net.URI
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

const val DEFAULT_ROOT = "https://jotfinch.aimo.plus"

fun validRoot(value: String): Boolean = runCatching {
    val uri = URI(value)
    uri.host != null && uri.userInfo == null && uri.fragment == null && uri.query == null &&
        uri.path.isEmpty() && (uri.scheme == "https" ||
        (uri.scheme == "http" && uri.host in setOf("localhost","127.0.0.1")))
}.getOrDefault(false)

class Settings(context: Context) {
    private val prefs = context.getSharedPreferences("sync", Context.MODE_PRIVATE)
    val root get() = prefs.getString("root", DEFAULT_ROOT) ?: DEFAULT_ROOT
    val bound get() = prefs.getBoolean("bound", false)
    @Synchronized fun bind(server: String) { if (root == server && !bound) prefs.edit().putBoolean("bound",true).apply() }
    val paused get() = prefs.getBoolean("paused", false)
    val configured get() = prefs.contains("credential")
    val active get() = !paused && configured
    private fun key(): SecretKey {
        val alias = "jotfinch-personal"
        val store = KeyStore.getInstance("AndroidKeyStore").also { it.load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance("AES", "AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        return generator.generateKey()
    }

    @Synchronized
    fun read(): Connection {
        val payload = Base64.decode(requireNotNull(prefs.getString("credential", null)), Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, payload, 0, 12))
        cipher.updateAAD(root.toByteArray())
        return Connection(root, String(cipher.doFinal(payload, 12, payload.size - 12), Charsets.UTF_8))
    }

    @Synchronized
    fun update(server: String, token: String, paused: Boolean, forget: Boolean = false) {
        require(validRoot(server))
        require(!bound || root == server)
        val edit = prefs.edit().putString("root", server).putBoolean("paused", paused)
        if (forget || server != root) edit.remove("credential")
        if (token.isNotBlank() && !forget) {
            require(token.all { it.code in 33..126 })
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key())
            cipher.updateAAD(server.toByteArray())
            val payload = cipher.iv + cipher.doFinal(token.toByteArray())
            edit.putString("credential", Base64.encodeToString(payload, Base64.NO_WRAP))
        }
        check(edit.commit())
    }
}

