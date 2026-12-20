package plus.aimo.jotfinch

import android.net.Uri
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors

/** In-process, loopback-only account fixture. No application credentials or external accounts. */
class AccountEndpoint : Closeable {
    private val server=ServerSocket(0,8,InetAddress.getByName("127.0.0.1"))
    val root="http://127.0.0.1:"+server.localPort
    private val workers=Executors.newCachedThreadPool()
    private val pending=ConcurrentHashMap<String,Pair<String,String>>()
    private val users=ConcurrentHashMap<String,String>()
    val posts=ConcurrentHashMap<String,CopyOnWriteArrayList<Note>>()
    val uploads=ConcurrentHashMap<String,ByteArray>()

    init {
        workers.execute {
            while (!server.isClosed) {
                val socket=runCatching { server.accept() }.getOrNull() ?: break
                workers.execute { runCatching { socket.use { response(it) } } }
            }
        }
    }

    fun issue(start:String, person:String):String {
        val request=Uri.parse(start)
        check(request.getQueryParameter("client")=="android")
        val code=uid()
        pending[code]=person to requireNotNull(request.getQueryParameter("challenge"))
        return "jotfinch://auth/callback?code="+code+"&state="+request.getQueryParameter("state")
    }
    fun invalidate() = users.clear()

    private fun user(id:String) = JSONObject().put("id",id).put("name","测试账号").put("email",id+"@example.org")
    private fun response(socket:Socket) {
        socket.soTimeout=5000
        val input=socket.getInputStream().buffered()
        fun line():String {
            val out=ByteArrayOutputStream()
            while (out.size()<8192) {
                val b=input.read()
                if (b==-1 || b==10) break
                if (b!=13) out.write(b)
            }
            return out.toString("UTF-8")
        }
        val path=line().split(" ")[1].substringBefore("?")
        val fields=mutableMapOf<String,String>()
        while (true) {
            val line=line()
            if(line.isEmpty()) break
            fields[line.substringBefore(':').lowercase()]=line.substringAfter(':').trim()
        }
        val bytes=ByteArray(fields["content-length"]?.toInt() ?: 0)
        java.io.DataInputStream(input).readFully(bytes)
        fun reply(json:JSONObject, status:Int=200) {
            val body=json.toString().toByteArray()
            val output=socket.getOutputStream()
            output.write("HTTP/1.1 $status Response\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: ${body.size}\r\n\r\n".toByteArray())
            output.write(body)
            output.flush()
        }
        if (path=="/api/auth/native-exchange") {
            val payload=JSONObject(String(bytes))
            val (id,expected)=requireNotNull(pending.remove(payload.getString("code")))
            check(payload.getString("client")=="android" && challenge(payload.getString("verifier"))==expected)
            val token=uid()
            users[token]=id
            reply(JSONObject().put("token",token).put("user",user(id)))
            return
        }
        if(path.startsWith("/objects/")) {
            check("authorization" !in fields)
            uploads[path.substringAfterLast('/')]=bytes
            reply(JSONObject())
            return
        }
        val token=fields["authorization"]?.removePrefix("Bearer ").orEmpty()
        val id=users[token] ?: return reply(JSONObject(),401)
        when(path) {
            "/api/auth/me" -> reply(JSONObject().put("user",user(id)))
            "/api/auth/logout" -> { users.remove(token); reply(JSONObject().put("ok",true)) }
            "/api/changes" -> reply(JSONObject().put("cursor",if(id=="a") 11 else 22)
                .put("notes",org.json.JSONArray()).put("more",false))
            "/api/notes" -> {
                val note=Note.parse(JSONObject(String(bytes)).getJSONObject("note")).copy(rev=1)
                posts.getOrPut(id) { CopyOnWriteArrayList() }.add(note)
                reply(JSONObject().put("note",note.json()))
            }
            "/api/attachments" -> reply(JSONObject().put("url",root+"/objects/"+id))
            else -> reply(JSONObject(),404)
        }
    }
    override fun close() { server.close();workers.shutdownNow() }
}
