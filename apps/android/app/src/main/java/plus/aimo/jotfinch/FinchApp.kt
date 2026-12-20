package plus.aimo.jotfinch

import android.app.Application
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.room.Room
import androidx.work.*
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

interface Observer {
    fun onSyncStatus(status: String)
    fun onChange(copies: Map<String, String> = emptyMap(), media: Boolean = false)
    fun onWriteError()
}

class FinchApp : Application() {
    lateinit var settings: Settings
    lateinit var dao: NotesDao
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
        dao = Room.databaseBuilder(this, FinchDatabase::class.java, "notes.db")
            .addMigrations(FinchDatabase.addBlockedFlag).build().notes()
        status = localStatus()
        getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(
            object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    main.post { if (visible) { trigger(); restartEvents() } }
                }
            })
    }

    private fun localStatus() = when {
        settings.paused -> "同步已暂停"
        !settings.configured -> "仅保存在本机"
        else -> "等待同步"
    }

    fun file(id: String) = File(filesDir, id)

    fun <T> io(task: () -> T, result: (T) -> Unit) {
        disk.execute {
            try {
                val value = task()
                main.post { result(value) }
            } catch (_: Exception) {
                main.post { observer?.onWriteError() }
            }
        }
    }

    fun foreground(listener: Observer) {
        observer = listener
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

    fun resetConnection() {
        epoch++
        nextMedia = 0
        workRequested = false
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
        val id = ++eventId
        events.execute {
            try {
                settings.read().events({ connection ->
                    if (eventId == id) stream = connection
                    eventId == id
                }) { cursor ->
                    if (eventId != id) return@events false
                    val behind = cursor > (dao.cursor() ?: 0L)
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
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .setInitialDelay(15, TimeUnit.SECONDS).build()
        WorkManager.getInstance(this).enqueueUniqueWork("notes", ExistingWorkPolicy.KEEP, request)
    }

    private fun notifyChanges(copies: Map<String, String> = emptyMap(), media: Boolean = false) {
        main.post { observer?.onChange(copies, media) }
    }

    private fun transfer(connection: Connection, job: Int) {
        for (media in dao.media()) {
            if (epoch != job || !settings.active) break
            try {
                connection.transfer(media, file(media.id))
                dao.complete(media.id)
                if (!media.upload) notifyChanges(media = true)
            } catch (_: Exception) {
                nextMedia = SystemClock.elapsedRealtime() + 15000
            }
        }
    }

    // Foreground requests and WorkManager share a single ordered writer. Acknowledgements never move the pull cursor.
    @Synchronized
    fun sync(worker: Boolean = false): Boolean {
        if (!settings.active) return true
        val job = epoch
        val request = requestId
        val copies = mutableMapOf<String,String>()
        var changed = false
        var ok = false
        var delay = 1500L
        var message = "离线 · 等待重连"
        try {
            val connection = settings.read()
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
                settings.bind(connection.root)
                if (job != epoch) return true
                val fork = dao.ack(id, payload, Note.parse(result.getJSONObject("note")), code == 409)
                if (fork != null) copies[id] = fork
                changed = true
            }
            do {
                if (job != epoch || !settings.active) return true
                val result = connection.api("changes?since=" + (dao.cursor() ?: 0)).second
                settings.bind(connection.root)
                if (job != epoch) return true
                val array = result.getJSONArray("notes")
                val page = List(array.length()) { Note.parse(array.getJSONObject(it)) }
                changed = dao.pull(page, result.getLong("cursor")) || changed
            } while (result.getBoolean("more"))
            if (dao.media().isNotEmpty() && !mediaRunning && (worker || SystemClock.elapsedRealtime() >= nextMedia)) {
                if (worker) transfer(connection, job) else {
                    mediaRunning = true
                    pictures.execute {
                        try { transfer(connection, job) } finally { mediaRunning = false }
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
                    401, 403 -> "密钥有误 · 已存本机"
                    400, 413, 422 -> "内容暂无法同步"
                    else -> "服务暂不可用"
                }
            } else if (error is java.security.GeneralSecurityException) message = "请重新输入密钥"
        } finally {
            if (changed) notifyChanges(copies)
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
        if ((applicationContext as FinchApp).sync(worker = true)) Result.success() else Result.retry()
}
