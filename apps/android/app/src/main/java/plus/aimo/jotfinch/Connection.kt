package plus.aimo.jotfinch

import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.URL

class ServiceFailure(val code: Int): IOException()
const val IMAGE_LIMIT = 10 * 1024 * 1024
fun InputStream.limitedCopy(out: OutputStream) {
    val buffer = ByteArray(32768)
    var bytes = 0
    while (true) {
        val n = read(buffer)
        if (n < 0) return
        bytes += n
        require(bytes <= IMAGE_LIMIT)
        out.write(buffer, 0, n)
    }
}

class Connection(private val root: String, private val key: String? = null) {
    private val sockets = mutableSetOf<HttpURLConnection>()
    @Volatile private var closed = false

    fun cancel() {
        val active = synchronized(sockets) {
            closed = true
            sockets.toList()
        }
        active.forEach { runCatching { it.disconnect() } }
    }

    fun checkOwner(expected: Account) {
        val actual = Account.parse(root,api("auth/me").second.getJSONObject("user"))
        if (actual.scope != expected.scope) throw ServiceFailure(401)
    }

    private fun release(http: HttpURLConnection) {
        synchronized(sockets) { sockets.remove(http) }
        http.disconnect()
    }
    private fun open(address: String): HttpURLConnection {
        val url = URL(address)
        require(url.protocol == "https" || (BuildConfig.DEBUG && url.protocol == "http" && url.host in listOf("localhost", "127.0.0.1")))
        return (url.openConnection() as HttpURLConnection).apply {
            synchronized(sockets) {
                if (closed) throw IOException()
                sockets.add(this)
            }
            connectTimeout = 8000
            readTimeout = 12000
            useCaches = false
            instanceFollowRedirects = false
        }
    }

    fun api(path: String, body: String? = null, allowConflict: Boolean = false): Pair<Int,JSONObject> {
        val http = open(root + "/api/" + path)
        try {
            if (key != null) http.setRequestProperty("Authorization", "Bearer " + key)
            if (body != null) {
                http.requestMethod = "POST"
                http.setRequestProperty("Content-Type", "application/json")
                http.doOutput = true
                http.outputStream.use { it.write(body.toByteArray()) }
            }
            val status = http.responseCode
            val stream = when {
                status in 200..299 -> http.inputStream
                allowConflict && status == 409 -> http.errorStream
                else -> throw ServiceFailure(status)
            }
            return status to stream.bufferedReader().use { JSONObject(it.readText()) }
        } finally {
            release(http)
        }
    }

    fun events(connect: (HttpURLConnection) -> Boolean, receive: (Long) -> Boolean) {
        val http = open(root + "/api/events")
        try {
            http.readTimeout = 45000
            if (key != null) http.setRequestProperty("Authorization", "Bearer " + key)
            http.setRequestProperty("Accept","text/event-stream")
            http.setRequestProperty("Accept-Encoding","identity")
            if (!connect(http)) return
            if (http.responseCode != 200) throw ServiceFailure(http.responseCode)
            http.inputStream.bufferedReader().use { reader ->
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.startsWith("data:")) {
                        val cursor = JSONObject(line.removePrefix("data:").trim()).getLong("cursor")
                        if (!receive(cursor)) break
                    }
                }
            }
        } finally {
            release(http)
        }
    }

    fun transfer(media: Media, file: File) {
        if (!media.upload && file.exists()) return
        val signed = if (media.upload) {
            val info = JSONObject().put("id", media.id).put("contentType", media.mime).put("size", file.length())
            api("attachments", info.toString()).second
        } else api("attachments/" + media.id).second
        // Signed storage URLs never receive the personal key, including redirects.
        val http = open(signed.getString("url"))
        try {
            if (media.upload) {
                http.requestMethod = "PUT"
                http.doOutput = true
                http.setRequestProperty("Content-Type", media.mime)
                http.setFixedLengthStreamingMode(file.length())
                file.inputStream().use { input -> http.outputStream.use { input.copyTo(it) } }
                if (http.responseCode !in 200..299) throw IOException()
            } else {
                if (http.responseCode !in 200..299) throw IOException()
                val partial = File(file.parentFile, file.name + ".part")
                try {
                    http.inputStream.use { input -> partial.outputStream().use { input.limitedCopy(it) } }
                    require(partial.length() > 0 && partial.renameTo(file))
                } finally {
                    partial.delete()
                }
            }
        } finally {
            release(http)
        }
    }
}
