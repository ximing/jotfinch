package plus.aimo.jotfinch

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.view.WindowManager
import android.widget.*
import androidx.core.content.IntentCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowCompat

data class Incoming(val text: String, val files: List<Uri>) {
    fun paragraphs(uploads: List<Media>, new: Boolean): List<Block> = buildList {
        if (text.isNotBlank()) text.lines().forEachIndexed { index, line ->
            add(Block(type = if (new && index == 0) "title" else "text",
                runs = if (line.isEmpty()) emptyList() else listOf(Run(line))))
        }
        for (upload in uploads) add(Block(type = "image", attachmentId = upload.id))
        if (uploads.isNotEmpty()) add(Block())
    }

    companion object {
        fun read(intent: Intent): Incoming {
            require(intent.action == Intent.ACTION_SEND || intent.action == Intent.ACTION_SEND_MULTIPLE)
            val type = requireNotNull(intent.type).lowercase()
            require(type.startsWith("text/") || type == "image/*" || type in imageKinds)
            val files = if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
                IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
            } else listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
            val streams = files.ifEmpty {
                val clips = intent.clipData
                if (clips == null) emptyList() else (0 until clips.itemCount).mapNotNull { clips.getItemAt(it).uri }
            }
            require(streams.all { it.scheme == "content" && !it.authority.isNullOrBlank() })
            if (streams.isNotEmpty()) {
                require(intent.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0)
            }
            require(!type.startsWith("image/") || streams.isNotEmpty())
            val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString().orEmpty()
                .replace("\u0000", "").replace("\uFFFC", "").trim()
            val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT)?.lineSequence()?.firstOrNull()?.trim().orEmpty()
            val content = if (subject.isNotBlank() && !text.startsWith(subject)) "$subject\n$text".trim() else text
            require(content.isNotBlank() || streams.isNotEmpty())
            return Incoming(content, streams)
        }
    }
}

fun Workspace.importShare(context: Context, input: Incoming, folder: String, target: String?): Note {
    val media = stageImages(context, input.files, true)
    try {
        return dao.acceptShare(target, folder, input.paragraphs(media, target == null), media)
    } catch (error: Exception) {
        media.forEach { file(it.id).delete() }
        throw error
    }
}

/** Never import on intent delivery. The device-only destination is selected first, even when signed in. */
class ShareActivity : Activity() {
    private val app get() = application as FinchApp
    private lateinit var active: Workspace
    private lateinit var input: Incoming
    private val destination by lazy { Spinner(this) }
    private val folder by lazy { Spinner(this) }
    private val target by lazy { Spinner(this) }
    private val warning by lazy { label("", 14f, dim) }
    private val confirm by lazy { chip("确认保存", true) { commit() } }
    private var names = listOf("")
    private var records = emptyList<Preview>()
    private var generation = 0
    private var writing = false

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(newBase.withThemeMode())
    }

    override fun onCreate(state: Bundle?) {
        applyActivityTheme()
        super.onCreate(state)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        applySystemBars()
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        input = runCatching { Incoming.read(intent) }.getOrNull() ?: run {
            toast("请选择文字、链接或可读取的图片")
            finish()
            return
        }
        active = app.space
        val user = active.account
        val spaces = listOfNotNull("仅存本机", user?.let { it.name.ifBlank { "个人空间" } + "  " + it.email })
        val body = column().apply {
            pad(22, 20)
            item(label("存到 Jotfinch", 25f, ink, true), MATCH, 56)
            item(label(input.text, 17f).apply { maxLines = 5; pad(12, 12); background = shape(card, 16) }, MATCH)
            if (input.files.isNotEmpty()) item(label(input.files.size.toString() + " 张图片 · 每张上限 10 MiB", 14f, dim), MATCH, 42)
            item(label("保存到", 14f, dim), MATCH, 40)
            item(destination, MATCH, 52)
            item(label("文件夹", 14f, dim), MATCH, 40)
            item(folder, MATCH, 52)
            item(label("目标备忘", 14f, dim), MATCH, 40)
            item(target, MATCH, 52)
            item(warning.apply { pad(2, 14) }, MATCH)
            item(row().apply {
                item(chip("取消") { finish() }, 0, 52, 1f)
                item(Space(this@ShareActivity), 12)
                item(confirm, 0, 52, 1f)
            }, MATCH)
        }
        val container = ScrollView(this).apply { addView(body) }
        ViewCompat.setOnApplyWindowInsetsListener(container) { view, insets ->
            val p = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            view.setPadding(p.left, p.top, p.right, p.bottom)
            insets
        }
        setContentView(container)
        confirm.isEnabled = false
        confirm.filterTouchesWhenObscured = true
        destination.choices(spaces)
        destination.onItemSelectedListener = listener { loadFolders() }
        folder.onItemSelectedListener = listener { loadTargets() }
    }

    private fun Spinner.choices(items: List<String>) {
        adapter = ArrayAdapter(this@ShareActivity, android.R.layout.simple_spinner_dropdown_item, items)
    }

    private fun listener(action: () -> Unit) = object : AdapterView.OnItemSelectedListener {
        override fun onItemSelected(parent: AdapterView<*>, view: View?, pos: Int, id: Long) { action() }
        override fun onNothingSelected(parent: AdapterView<*>) {}
    }

    private fun toast(text: String) = Toast.makeText(this, text, Toast.LENGTH_LONG).show()
    private fun <T> work(task: Workspace.() -> T, done: (T) -> Unit) {
        val local = destination.selectedItemPosition == 0
        val sequence = ++generation
        confirm.isEnabled = false
        app.disk.execute {
            val result = runCatching {
                check(active === app.space)
                val owner = if (local && active.account != null) Workspace(applicationContext, null, null) else active
                try { owner.task() } finally { if (owner !== active) owner.close() }
            }
            runOnUiThread {
                if (isDestroyed || sequence != generation) return@runOnUiThread
                if (active !== app.space) {
                    toast("账号已变更，请重新分享")
                    finish()
                } else result.fold(done) {
                    toast("未能保存，请检查访问权限、存储空间及图片格式与大小")
                    if (writing) {
                        writing = false
                        setBusy(false)
                    }
                }
            }
        }
    }

    private fun loadFolders() {
        if (writing) return
        records = emptyList()
        names = emptyList()
        folder.isEnabled = false
        target.isEnabled = false
        warning.text = if (destination.selectedItemPosition == 0) "只保存在本机空间，不上传。"
            else "确认后保存到此账号，按该账号的同步设置上传。"
        work({ dao.folders() }) {
            names = listOf("") + it
            folder.choices(names.map { name -> name.ifEmpty { DEFAULT_FOLDER } })
            folder.isEnabled = true
        }
    }

    private fun loadTargets() {
        if (writing) return
        val current = names.getOrNull(folder.selectedItemPosition) ?: return
        target.isEnabled = false
        work({ dao.list(false, current, "") }) {
            records = it
            target.choices(listOf("新建备忘") + it.map { row -> "追加到 · " + row.title })
            target.isEnabled = true
            confirm.isEnabled = true
        }
    }

    private fun setBusy(value: Boolean) {
        listOf(destination, folder, target, confirm).forEach { it.isEnabled = !value }
        confirm.text = if (value) "正在保存…" else "确认保存"
    }

    private fun commit() {
        if (writing || !confirm.isEnabled) return
        if (active !== app.space) {
            toast("账号已变更，请重新分享")
            finish()
            return
        }
        val account = destination.selectedItemPosition != 0
        val name = names.getOrNull(folder.selectedItemPosition) ?: return
        val append = records.getOrNull(target.selectedItemPosition - 1)?.id
        writing = true
        setBusy(true)
        work({ importShare(this@ShareActivity, input, name, append) }) {
            if (account || active.account == null) {
                app.observer?.onChange()
                app.trigger(true)
            }
            toast(if (account) "已保存到所选账号" else "已保存到本机空间")
            finish()
        }
    }
}
