package plus.aimo.jotfinch

import org.json.JSONObject
import java.net.URI
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64

const val DEFAULT_ROOT = "https://jotfinch.aimo.plus"

fun validRoot(value: String): Boolean = runCatching {
    val uri = URI(value)
    uri.host != null && uri.userInfo == null && uri.fragment == null && uri.query == null &&
        uri.path.isEmpty() && (uri.port == -1 || uri.port in 1..65535) &&
        (uri.scheme == "https" || (BuildConfig.DEBUG && uri.scheme == "http" && uri.host in setOf("localhost","127.0.0.1")))
}.getOrDefault(false)

private fun ByteArray.web64(): String = Base64.getUrlEncoder().withoutPadding().encodeToString(this)
private fun nonce() = ByteArray(32).also { SecureRandom().nextBytes(it) }.web64()
fun challenge(verifier: String): String = MessageDigest.getInstance("SHA-256")
    .digest(verifier.toByteArray(Charsets.US_ASCII)).web64()

/** The local space is never the source or destination of a network request. */
data class Account(val root: String, val id: String, val email: String, val name: String) {
    init { require(validRoot(root) && id.isNotBlank()) }
    // Disk paths use only fixed length, filename-safe output, never remote user strings.
    val scope = challenge(root + "/" + Base64.getUrlEncoder().encodeToString(id.toByteArray()))
    fun json() = JSONObject().put("root",root).put("id",id).put("email",email).put("name",name)
    companion object {
        fun parse(root: String, user: JSONObject) = Account(root,user.getString("id"),
            user.optString("email"),user.optString("name"))
    }
}

/** No data class toString for objects carrying verifiers, tickets or bearer credentials. */
class LoginAttempt(val root: String, val verifier: String = nonce(), val state: String = nonce(),
                   private val started: Long = System.currentTimeMillis()) {
    init { require(validRoot(root)) }
    fun url(switch: Boolean) = root + "/api/auth/oidc/start?client=android&challenge=" +
        challenge(verifier) + "&state=" + state + if (switch) "&switch=1" else ""
    fun encode() = JSONObject().put("root",root).put("verifier",verifier).put("state",state)
        .put("started",started).toString()

    fun validatedCode(callback: String, now: Long = System.currentTimeMillis()): String? {
        if (now - started !in 0..600000L) return null
        val uri = runCatching { URI(callback) }.getOrNull() ?: return null
        if (uri.scheme != "jotfinch" || uri.rawAuthority != "auth" ||
            uri.rawPath != "/callback" || uri.rawFragment != null) return null
        val fields = uri.rawQuery?.split('&')?.map { it.substringBefore('=') to it.substringAfter('=',"") }
            ?: return null
        if (fields.size != 2 || fields.map { it.first }.toSet() != setOf("code","state")) return null
        val args = fields.toMap()
        if (!MessageDigest.isEqual(state.toByteArray(), args.getValue("state").toByteArray())) return null
        return args.getValue("code").takeIf { it.matches(Regex("[A-Za-z0-9._~-]{1,512}")) }
    }
    fun exchange(code: String): Session {
        val payload = JSONObject().put("client","android").put("code",code).put("verifier",verifier)
        val result = Connection(root).api("auth/native-exchange",payload.toString()).second
        val account = Account.parse(root,result.getJSONObject("user"))
        val session = Session(account,result.getString("token"))
        session.connection().checkOwner(account)
        return session
    }
    companion object {
        fun decode(value: String): LoginAttempt {
            val obj = JSONObject(value)
            return LoginAttempt(obj.getString("root"),obj.getString("verifier"),obj.getString("state"),obj.getLong("started"))
        }
    }
}

class Session(val account: Account, val token: String) {
    init { require(token.isNotEmpty() && token.all { it.code in 33..126 }) }
    fun connection() = Connection(account.root,token)
    fun revoke() = runCatching { connection().api("auth/logout","{}") }.isSuccess
}
