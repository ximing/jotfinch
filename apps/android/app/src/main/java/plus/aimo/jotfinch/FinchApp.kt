package plus.aimo.jotfinch

import android.app.Application
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.work.*
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

interface Observer {
    fun onSyncStatus(status: String)
    fun onChange(copies: Map<String, String> = emptyMap(), media: Boolean = false)
    fun onWriteError()
    fun onAccountChanged()
    fun onLoginMessage(message: String)
}

class FinchApp : Application() {
    lateinit var settings: Settings
    @Volatile lateinit var space: Workspace
        private set
    private val auth = Executors.newCachedThreadPool()
    private var loginSequence = 0
    private var authNotice: String? = null
    val disk = Executors.newSingleThreadExecutor()
    private val net = Executors.newSingleThreadScheduledExecutor()
    private val events = Executors.newSingleThreadExecutor()
    private val pictures = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val schedule = Runnable { net.execute { sync() } }
    private val reconnect = Runnable { startEvents() }
    @Volatile private var eventId = 0
    @Volatile private var stream: java.net.HttpURLConnection? = null
    @Volatile private var live = false
    @Volatile private var requestId = 0
    private var retryStream = 1500L
    @Volatile private var epoch = 0
    @Volatile private var visible = false
    @Volatile private var nextMedia = 0L
    @Volatile private var mediaRunning = false
    private var backoff = 0L
    private var firstChange = 0L
    private var workRequested = false
    var observer: Observer? = null
    var status = "已存本机"
        private set

    override fun onCreate() {
        super.onCreate()
        check(android.os.Process.is64Bit() && android.os.Build.SUPPORTED_64_BIT_ABIS.firstOrNull() == "arm64-v8a") {
            "Jotfinch requires an ARM64 Android runtime"
        }
        System.loadLibrary("jotfinch_arch")
        settings = Settings(this)
        val account = settings.account()
        val session = account?.let { settings.session(it) }
        if (account != null && session == null) settings.expire()
        space = Workspace(this,account,session)
        if (settings.paused) space.detach()
        // Do not run work scheduled with v0.1's shared key against any personal space.
        WorkManager.getInstance(this).cancelUniqueWork("notes")
        status = localStatus()
        getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(
            object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    main.post { if (visible) { trigger(); restartEvents() } }
                }
            })
    }

    private fun localStatus() = when {
        settings.expired -> "登录已过期"
        settings.paused -> "同步已暂停"
        !settings.configured -> "仅保存在本机"
        else -> "等待同步"
    }

    fun <T> io(task: Workspace.() -> T, result: (T) -> Unit) {
        val owner = space
        disk.execute {
            try {
                val value = owner.task()
                main.post { if (owner === space) result(value) }
            } catch (_: Exception) {
                main.post { if (owner === space) observer?.onWriteError() }
            }
        }
    }

    fun foreground(listener: Observer) {
        observer = listener
        authNotice?.let { listener.onLoginMessage(it); authNotice = null }
        visible = true
        trigger()
        restartEvents()
    }

    fun background(listener: Observer) {
        if (observer != listener) return
        observer = null
        visible = false
        stopEvents()
        main.removeCallbacks(schedule)
        if (settings.active) net.execute { sync() }
    }

    private fun notice(message: String) {
        val current = observer
        if (current == null) authNotice = message else current.onLoginMessage(message)
    }

    private fun install(next: Workspace) {
        val previous = space
        epoch++
        stopEvents()
        val oldNetwork = previous.detach()
        space = next
        auth.execute { oldNetwork?.cancel() }
        // Existing writes drain on the old database before closing it, including when offline.
        disk.execute { previous.close() }
        WorkManager.getInstance(this).cancelUniqueWork("notes-"+previous.id)
        observer?.onAccountChanged()
        resetConnection()
    }

    fun signOut() {
        loginSequence++
        val previous = space.session
        settings.signOut()
        install(Workspace(this,null,null))
        if (previous != null) auth.execute {
            if (!previous.revoke()) main.post {
                if (space.account == null) notice("已退出本机，暂时无法通知服务器")
            }
        }
    }

    fun loginUrl(root: String, switch: Boolean): String {
        loginSequence++
        return settings.begin(root).url(switch || settings.switchPrompt)
    }

    fun callback(uri: String) {
        val pending = runCatching { settings.consume(uri) }.getOrNull()
        if (pending == null) {
            notice("登录未完成或链接已失效，请重新登录")
            return
        }
        val seq = ++loginSequence
        display("正在登录…")
        auth.execute {
            val next = runCatching { pending.first.exchange(pending.second) }.getOrNull()
            main.post {
                if (seq != loginSequence) {
                    auth.execute { next?.revoke() }
                } else if (next == null) {
                    display(localStatus())
                    notice("登录失败，请检查网络并重新登录")
                } else {
                    val old = space.session
                    try {
                        val newSpace = Workspace(this,next.account,next)
                        settings.activate(next)
                        install(newSpace)
                        if (old != null && old.token != next.token) auth.execute { old.revoke() }
                        notice("已进入个人空间")
                    } catch (_: Exception) {
                        auth.execute { next.revoke() }
                        display(localStatus())
                        notice("无法安全保存会话，请重试")
                    }
                }
            }
        }
    }

    fun pause(value: Boolean) {
        settings.pause(value)
        if (value) {
            val old = space.detach()
            auth.execute { old?.cancel() }
        } else if (!settings.expired) {
            space.resume()
        }
        resetConnection()
    }

    private fun resetConnection() {
        epoch++
        nextMedia = 0
        workRequested = false
        display(localStatus())
        trigger()
        restartEvents()
    }

    private fun stopEvents() {
        eventId++
        main.removeCallbacks(reconnect)
        live = false
        val active = stream
        stream = null
        if (active != null) pictures.execute { active.disconnect() }
    }

    private fun restartEvents() {
        stopEvents()
        retryStream = 1500L
        startEvents()
    }

    private fun startEvents() {
        if (!visible || !settings.active) return
        val owner = space
        val connection = owner.network ?: return
        val id = ++eventId
        events.execute {
            try {
                connection.events({ connection ->
                    if (eventId == id) stream = connection
                    eventId == id
                }) { cursor ->
                    if (eventId != id) return@events false
                    val behind = cursor > (owner.dao.cursor() ?: 0L)
                    main.post {
                        if (eventId == id) {
                            retryStream = 1500L
                            live = true
                            if (behind) trigger()
                        }
                    }
                    true
                }
            } catch (_: Exception) {
                // Pulling remains available if an intermediary drops the event stream.
            } finally {
                main.post {
                    if (eventId == id && visible && settings.active) {
                        if (live) trigger()
                        live = false
                        stream = null
                        main.postDelayed(reconnect, retryStream + (0..500).random())
                        retryStream = minOf(retryStream * 2, 60000L)
                    }
                }
            }
        }
    }

    private fun display(value: String) {
        status = value
        observer?.onSyncStatus(value)
    }

    fun trigger(debounce: Boolean = false) {
        requestId++
        main.removeCallbacks(schedule)
        if (!settings.active) {
            display(localStatus())
            return
        }
        if (!debounce) {
            firstChange = 0
            if (visible) main.post(schedule)
        } else {
            val now = SystemClock.elapsedRealtime()
            if (firstChange == 0L) firstChange = now
            val wait = (2000 - (now - firstChange)).coerceIn(0, 400)
            display("已存本机 · 待同步")
            if (visible) main.postDelayed(schedule, wait)
            enqueueRetry()
        }
    }

    private fun enqueueRetry() {
        if (workRequested) return
        workRequested = true
        val request = OneTimeWorkRequest.Builder(UploadWorker::class.java)
            .setInputData(Data.Builder().putString("scope",space.id).build())
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .setInitialDelay(15, TimeUnit.SECONDS).build()
        WorkManager.getInstance(this).enqueueUniqueWork("notes-"+space.id, ExistingWorkPolicy.KEEP, request)
    }

    private fun notifyChanges(owner: Workspace, copies: Map<String, String> = emptyMap(), media: Boolean = false) {
        main.post { if (owner === space) observer?.onChange(copies, media) }
    }

    private fun transfer(owner: Workspace, connection: Connection, job: Int) {
        val dao = owner.dao
        for (media in dao.media()) {
            if (epoch != job || !settings.active) break
            try {
                connection.transfer(media, owner.file(media.id))
                if (epoch != job) break
                dao.complete(media.id)
                if (!media.upload) notifyChanges(owner,media = true)
            } catch (_: Exception) {
                if (epoch != job) break
                nextMedia = SystemClock.elapsedRealtime() + 15000
            }
        }
    }

    // Foreground requests and WorkManager share a single ordered writer. Acknowledgements never move the pull cursor.
    @Synchronized
    fun sync(worker: Boolean = false, expected: String? = null): Boolean {
        val job = epoch
        val owner = space
        if (worker && expected != owner.id) return true
        if (!settings.active || owner.account == null) return true
        val connection = owner.network ?: return true
        val dao = owner.dao
        val request = requestId
        val copies = mutableMapOf<String,String>()
        var changed = false
        var ok = false
        var delay = 1500L
        var message = "离线 · 等待重连"
        try {
            if (!owner.verified) {
                connection.checkOwner(owner.account)
                owner.verified = true
            }
            for (id in dao.dirty()) {
                if (job != epoch || !settings.active) return true
                val payload = dao.prepare(id) ?: continue
                val (code, result) = try {
                    connection.api("notes", payload, true)
                } catch (error: ServiceFailure) {
                    if (error.code !in setOf(400, 413, 422)) throw error
                    dao.reject(id, payload)
                    changed = true
                    continue
                }
                if (job != epoch) return true
                val fork = dao.ack(id, payload, Note.parse(result.getJSONObject("note")), code == 409)
                if (fork != null) copies[id] = fork
                changed = true
            }
            do {
                if (job != epoch || !settings.active) return true
                val result = connection.api("changes?since=" + (dao.cursor() ?: 0)).second
                if (job != epoch) return true
                val array = result.getJSONArray("notes")
                val page = List(array.length()) { Note.parse(array.getJSONObject(it)) }
                changed = dao.pull(page, result.getLong("cursor")) || changed
            } while (result.getBoolean("more"))
            if (dao.media().isNotEmpty() && !mediaRunning && (worker || SystemClock.elapsedRealtime() >= nextMedia)) {
                if (worker) transfer(owner, connection, job) else {
                    mediaRunning = true
                    pictures.execute {
                        try { transfer(owner, connection, job) } finally { mediaRunning = false }
                    }
                }
            }
            val dirty = dao.dirty().isNotEmpty()
            val hasMedia = dao.media().isNotEmpty()
            ok = !dirty && !hasMedia
            backoff = 0
            message = when {
                dirty -> "已存本机 · 待同步"
                dao.hasBlocked() -> "部分仅存本机 · 修改后重试"
                hasMedia -> "图片待同步"
                else -> "已同步"
            }
            delay = when {
                dirty -> 400
                hasMedia || !live -> 1500
                else -> 60000
            }
        } catch (error: Exception) {
            backoff = if (backoff == 0L) 2000 else minOf(60000, backoff * 2)
            delay = backoff + (0..500).random()
            if (error is ServiceFailure) {
                message = when (error.code) {
                    401, 403 -> {
                        main.post {
                            if (job == epoch && owner === space) {
                                settings.expire()
                                val previous = space.detach()
                                auth.execute { previous?.cancel() }
                                resetConnection()
                            }
                        }
                        "登录已过期"
                    }
                    400, 413, 422 -> "内容暂无法同步"
                    else -> "服务暂不可用"
                }
            } else if (error is java.security.GeneralSecurityException) message = "请重新登录"
        } finally {
            if (changed) notifyChanges(owner,copies)
            main.post {
                if (job == epoch && settings.active) {
                    if (worker) workRequested = false
                    if (requestId == request) {
                        main.removeCallbacks(schedule)
                        firstChange = 0
                        display(message)
                        if (visible) main.postDelayed(schedule, delay)
                    }
                    if (!ok && !worker) enqueueRetry()
                }
            }
        }
        return ok
    }
}

class UploadWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    override fun doWork(): Result =
        if ((applicationContext as FinchApp).sync(worker = true, expected = inputData.getString("scope"))) Result.success() else Result.retry()
}
