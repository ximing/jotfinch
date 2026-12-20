package plus.aimo.jotfinch

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.widget.Spinner
import android.text.Spanned
import android.text.style.BackgroundColorSpan
import androidx.core.content.FileProvider
import android.graphics.Bitmap
import android.app.UiModeManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.MotionEvent
import android.view.PixelCopy
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.EditText
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import android.os.Bundle
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.widget.TextView
import java.io.File

/** Run via am instrument against a disposable debug installation, never the production package. */
class DeviceTests : Instrumentation() {
    private var options = Bundle()
    private lateinit var main: MainActivity
    private lateinit var app: FinchApp
    private var inbound: ShareActivity? = null
    private val data get() = targetContext.filesDir

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        options = arguments ?: Bundle()
        start()
    }

    private fun flatten(view:View): List<View> = if(view is ViewGroup) {
        listOf(view) + (0 until view.childCount).flatMap { flatten(view.getChildAt(it)) }
    } else listOf(view)

    private fun views() = flatten(main.window.decorView)
    private fun until(message:String, check:()->Boolean) {
        repeat(100) {
            if (check()) return
            SystemClock.sleep(100)
        }
        error(message)
    }
    private fun ui(check:()->Unit) {
        var caught:Throwable? = null
        runOnMainSync { try { check() } catch(t:Throwable) { caught=t } }
        caught?.let { throw it }
        waitForIdleSync()
    }
    private fun open(title:String):NoteEditor {
        var opened=false
        until("note missing from list") {
            ui {
                val row=views().filterIsInstance<TextView>().firstOrNull { it.text.toString()==title }
                if (row!=null) {
                    var box:View=row
                    while (!box.isClickable) box=box.parent as View
                    opened=box.performClick()
                }
            }
            opened
        }
        var editor:NoteEditor?=null
        until("editor missing") {
            ui { editor=views().filterIsInstance<NoteEditor>().firstOrNull() }
            editor!=null
        }
        return requireNotNull(editor)
    }
    /** Capture only this test activity's surface, never the status bar or another application. */
    private fun capture(name: String) {
        if (options.getString("screenshots") != "yes") return
        check(app.space.account?.id == "preview")
        SystemClock.sleep(450)
        val ready = CountDownLatch(1)
        var result = PixelCopy.ERROR_UNKNOWN
        val view = main.window.decorView
        val image = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        ui {
            PixelCopy.request(main.window, image, {
                result = it
                ready.countDown()
            }, Handler(Looper.getMainLooper()))
        }
        check(ready.await(3, TimeUnit.SECONDS) && result == PixelCopy.SUCCESS)
        File(data, "library-" + name + ".png").outputStream().use {
            image.compress(Bitmap.CompressFormat.PNG, 100, it)
        }
        image.recycle()
    }

    override fun callActivityOnCreate(activity:Activity,state: Bundle?) {
        super.callActivityOnCreate(activity,state)
        if(activity is MainActivity) main=activity
        if(activity is ShareActivity) inbound=activity
    }
    private fun launch() {
        sendStatus(1,Bundle().apply { putString("step","launch") })
        val target=targetContext.packageName+"/"+MainActivity::class.java.name
        uiAutomation.executeShellCommand("am start -n "+target).use { android.os.ParcelFileDescriptor.AutoCloseInputStream(it).readBytes() }
        until("activity not launched") {
            var ready = false
            ui { ready = ::main.isInitialized && main.window.decorView.width > 0 }
            ready
        }
        sendStatus(1,Bundle().apply { putString("step","rendered") })
        waitForIdleSync()
        SystemClock.sleep(500)
    }
    private fun click(desc:String) {
        ui { check(views().first { it.contentDescription==desc }.performClick()) }
    }
    private fun smoke() {
        check(!app.settings.configured) { "Use a new debug installation for the local smoke test" }
        launch()
        val title="便签测试 " + System.currentTimeMillis()
        click("新建备忘录")
        ui {
            val e=views().filterIsInstance<NoteEditor>().first()
            e.text.append(title+"\n")
            e.setSelection(e.length())
        }
        click("清单")
        ui {
            val e=views().filterIsInstance<NoteEditor>().first()
            e.text.append("鸡蛋\n牛奶")
            e.setSelection(e.length()-2,e.length())
            e.format { it.copy(bold=true) }
            e.toggle(1)
        }
        click("完成")
        until("write missing") { app.space.dao.list(false,null,title).isNotEmpty() }
        val note=open(title)
        ui {
            check(note.blocks[1].checked)
            check(note.blocks[2].runs.single().bold)
        }
    }

    private fun rejection() {
        val db = androidx.room.Room.inMemoryDatabaseBuilder(targetContext, FinchDatabase::class.java).build()
        try {
            val dao=db.notes()
            val first=Note()
            val second=Note()
            dao.save(first,first)
            dao.save(second,second)
            val payload=requireNotNull(dao.prepare(first.id))
            dao.reject(first.id,payload)
            val preserved=requireNotNull(dao.get(first.id))
            check(preserved.blocked && preserved.pending && preserved.flight==null)
            check(Note.read(preserved.body) == first && dao.dirty()==listOf(second.id))
            dao.save(first,first.copy(folder="修正"))
            check(!dao.hasBlocked() && first.id in dao.dirty())
            val next=requireNotNull(dao.prepare(first.id))
            check(payload!=next)
            val edit=first.copy(folder="修正")
            dao.save(edit,edit.copy(folder="修正 2"))
            dao.reject(first.id,next)
            check(!dao.hasBlocked() && first.id in dao.dirty())
        } finally { db.close() }
    }

    private fun callback(uri: String) {
        val intent=android.content.Intent(android.content.Intent.ACTION_VIEW,android.net.Uri.parse(uri))
        ui { callActivityOnNewIntent(main,intent) }
    }

    /** The host may automate an isolated external browser without exposing test credentials to the APK. */
    private fun linked(mode:String) {
        val endpoint=requireNotNull(options.getString("server"))
        require(endpoint.startsWith("http://localhost:") || endpoint.startsWith("http://127.0.0.1:"))
        launch()
        when (mode) {
            "prepare" -> {
                check(app.space.account == null || app.space.account?.root == endpoint)
                ui {
                    if (app.space.account!=null) app.signOut()
                    File(data,"login-url").writeText(app.loginUrl(endpoint,true))
                }
            }
            "exchange" -> {
                val file=File(data,"login-return")
                val url=file.readText().trim()
                check(file.delete())
                callback(url)
                until("account not connected") { app.space.account?.root==endpoint && app.status=="已同步" }
                val prefix=options.getString("prefix") ?: "Android"
                val marker=options.getString("write")
                val denied=options.getString("deny")
                if (denied!=null) check(app.space.dao.list(false,null,prefix+denied).isEmpty())
                if (marker!=null) {
                    click("新建备忘录")
                    ui {
                        views().filterIsInstance<NoteEditor>().first().text.append(prefix+marker)
                    }
                    click("完成")
                    until("write not confirmed") {
                        app.space.dao.list(false,null,prefix+marker).any { !it.pending }
                    }
                }
                val required=options.getString("require")
                if (required!=null) check(app.space.dao.list(false,null,prefix+required).isNotEmpty())
            }
            "signout" -> {
                check(app.space.account?.root==endpoint)
                ui { app.signOut() }
                check(!app.settings.configured && app.space.account==null)
            }
        }
    }

    private fun accounts() {
        check(!app.settings.configured) { "Run on a signed-out debug installation" }
        launch()
        val previous=app.space.dao.list(false,null,"").map { it.id }
        val img=uid()
        AccountEndpoint().use { service ->
            fun login(person:String) {
                var start=""
                ui { start=app.loginUrl(service.root,true) }
                val address=service.issue(start,person)
                callback(address)
                until("authenticated workspace") {
                    app.space.account?.id==person && app.space.verified && app.status=="已同步"
                }
                check(app.settings.consume(address)==null)
                check(app.space.dao.list(false,null,"").none { it.id in previous })
            }
            try {
                login("a")
                ui { app.pause(true) }
                val a=app.space
                val first="甲的离线笔记"
                check(a.dao.editFolder(null, "仅在甲的设备") == null)
                click("新建备忘录")
                ui { views().filterIsInstance<NoteEditor>().first().text.append(first) }
                until("offline edit") { a.dao.dirty().size==1 }
                val id=a.dao.dirty().single()
                val pixels=Bitmap.createBitmap(4,4,Bitmap.Config.ARGB_8888)
                a.file(img).outputStream().use { pixels.compress(Bitmap.CompressFormat.PNG,100,it) }
                val attachment=a.file(img).readBytes()
                a.dao.queue(Media(img,"image/png",true))
                ui { views().filterIsInstance<NoteEditor>().first().insertImage(img) }
                until("image persisted") { Note.read(a.dao.get(id)!!.body).blocks.any { it.attachmentId==img } }
                check(service.posts.isEmpty())
                ui { app.signOut() }
                check(app.space.account==null && app.space.dao.get(id)==null)
                login("b")
                val b=app.space
                check(!b.file(img).exists() && b.dao.media().isEmpty())
                check(b.dao.get(id)==null && b.dao.dirty().isEmpty() && b.dao.versions(id).isEmpty())
                check(b.dao.cursor()==22L)
                check("仅在甲的设备" !in b.dao.folders())
                ui {
                    check(views().filterIsInstance<TextView>().none { first in it.text.toString() })
                    check(views().none { it is NoteEditor })
                }
                click("新建备忘录")
                ui { views().filterIsInstance<NoteEditor>().first().text.append("乙的独立笔记") }
                click("完成")
                until("second user's write") { service.posts["b"]?.size==1 && b.dao.dirty().isEmpty() }
                check(service.posts.getValue("b").none { it.id==id })
                check(service.uploads.isEmpty())
                ui { app.signOut() }
                login("a")
                until("first user's pending changes") {
                    service.posts["a"]?.any { it.id==id }==true && app.space.dao.dirty().isEmpty() &&
                        service.uploads["a"]?.contentEquals(attachment)==true
                }
                check(app.space.dao.cursor()==11L)
                check(app.space.dao.versions(id).isNotEmpty())
                check("仅在甲的设备" in app.space.dao.folders())
                check(app.space.file(img).readBytes().contentEquals(attachment))
                check(app.space.dao.list(false,null,"乙的独立笔记").isEmpty())
                check(service.posts.getValue("b").none { it.id==id })
                check(service.uploads["b"]==null)
                service.invalidate()
                ui { app.trigger() }
                until("session expiration") { app.settings.expired }
                check(app.space.dao.get(id)!=null)
            } finally {
                ui { app.signOut() }
                check(app.space.dao.list(false,null,"").map { it.id } == previous)
            }
        }
    }

    private fun migrateLibrary() {
        val testName = "legacy-" + uid() + ".db"
        fun database() = androidx.room.Room.databaseBuilder(targetContext, FinchDatabase::class.java, testName)
            .addMigrations(FinchDatabase.addLibrary, FinchDatabase.addHistory).build()
        val original = Note(blocks = listOf(Block(type = "check", runs = listOf(Run("迁移测试", true, "l")))))
        val before = database()
        try {
            val old = before.notes()
            old.save(original, original)
            old.prepare(original.id)
            old.mark(Watermark(seq = 37))
            val frozen = requireNotNull(old.get(original.id))
            // Reconstruct the v2 schema in a throwaway test database, keeping the original note and outbox.
            before.openHelper.writableDatabase.apply {
                execSQL("DROP TABLE note_history")
                execSQL("DROP TABLE local_folders")
                execSQL("DROP TABLE tasks")
                version = 2
            }
            before.close()
            val after = database()
            try {
                val dao = after.notes()
                check(dao.library(LibraryFilter(tasks = true)).rows.single().blockId == original.blocks[0].id)
                check(dao.get(original.id) == frozen && dao.cursor() == 37L)
                check(dao.editFolder(null, "本地空文件夹") == null)
            } finally { after.close() }
            val reopened = database()
            try {
                check("本地空文件夹" in reopened.notes().folders())
            } finally { reopened.close() }
        } finally {
            before.close()
            targetContext.deleteDatabase(testName)
        }
    }

    private fun libraryData() {
        val db = androidx.room.Room.inMemoryDatabaseBuilder(targetContext, FinchDatabase::class.java).build()
        try {
            val dao = db.notes()
            val task = Block(type = "check", runs = listOf(Run("湖边", true, "l")))
            val original = Note(folder = "散步", rev = 2, pinned = true, blocks = listOf(task))
            val deleted = original.copy(id = uid(), deleted = true)
            check(dao.pull(listOf(original, deleted), 1))
            check(dao.editFolder(null, "备用") == null)
            check(dao.editFolder(null, "备用") != null)
            check(dao.editFolder(null, "默认") != null)
            check(dao.editFolder("散步", "户外") == null)
            check(dao.dirty() == listOf(original.id))
            check(Note.read(requireNotNull(dao.get(deleted.id)).body) == deleted)
            val listing = dao.library(LibraryFilter())
            check(listing.folders == mapOf("" to 0, "备用" to 0, "户外" to 1))
            check(listing.deleted == 1 && listing.pinned == 1 && listing.total == 1)
            val filter = LibraryFilter(tasks = true, folder = "户外")
            check(dao.library(filter).rows.single().blockId == task.id)
            val flight = requireNotNull(dao.prepare(original.id))
            check(dao.checkTask(original.id, task.id, true))
            check(!dao.checkTask(deleted.id, task.id, true))
            check(!dao.checkTask(original.id, uid(), true))
            val server = original.copy(rev = 3, folder = "户外")
            check(dao.ack(original.id, flight, server, false) == null)
            check(dao.library(filter).rows.single().checked)
            val changed = Note.read(requireNotNull(dao.get(original.id)).body)
            check(changed.blocks.single() == task.copy(checked = true))
            check(changed.rev == 3L && changed.folder == "户外")
            check(dao.dirty() == listOf(original.id))
            dao.save(changed, changed.copy(blocks = listOf(Block())))
            check(dao.library(filter).rows.isEmpty())
        } finally { db.close() }
    }

    private fun page() = views().filterIsInstance<LibraryPage>().single()
    private fun tapLabel(label: String) {
        ui {
            val node = views().filterIsInstance<TextView>().first { it.text.toString() == label && it.isClickable }
            check(node.performClick())
        }
    }
    private fun shown(text: String) {
        until("row not visible") {
            var visible = false
            ui { visible = views().filterIsInstance<TextView>().any { it.text.toString() == text && it.isShown } }
            visible
        }
    }

    private fun swipeDrawer(open: Boolean) {
        ui {
            val view = page()
            val time = SystemClock.uptimeMillis()
            for (index in 0..8) {
                val x = 5f + view.width * .68f * (if (open) index else 8-index) / 8f
                val action = when (index) {
                    0 -> MotionEvent.ACTION_DOWN
                    8 -> MotionEvent.ACTION_UP
                    else -> MotionEvent.ACTION_MOVE
                }
                val event = MotionEvent.obtain(time, time + index * 20, action, x, view.height / 2f, 0)
                view.dispatchTouchEvent(event)
                event.recycle()
            }
        }
        SystemClock.sleep(380)
        ui { check(page().drawerOpen == open) }
    }

    private fun node(text: String): AccessibilityNodeInfo? {
        val root = uiAutomation.rootInActiveWindow ?: return null
        if (root.packageName.toString() != targetContext.packageName) return null
        return root.findAccessibilityNodeInfosByText(text).firstOrNull {
            it.text?.toString() == text || it.contentDescription?.toString() == text
        }
    }

    private fun fillPrompt(hint: String, value: String, action: String) {
        until("prompt") { node(hint) != null }
        val input = requireNotNull(node(hint))
        check(input.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, value)
        }))
        until("prompt commit") { node(action)?.performAction(AccessibilityNodeInfo.ACTION_CLICK) == true }
        SystemClock.sleep(400)
    }

    private fun largerTypeLayouts() {
        ui {
            for ((width, height) in listOf(320 to 560, 640 to 288)) {
                val configuration = android.content.res.Configuration(main.resources.configuration)
                configuration.fontScale = 2f
                configuration.screenWidthDp = width
                configuration.screenHeightDp = height
                configuration.orientation = if (width > height) android.content.res.Configuration.ORIENTATION_LANDSCAPE
                    else android.content.res.Configuration.ORIENTATION_PORTRAIT
                val c = android.view.ContextThemeWrapper(main.createConfigurationContext(configuration), R.style.AppTheme)
                val adapter = NoteAdapter(c, {}, {}, {})
                val view = LibraryPage(c, adapter, LibraryFilter(), {}, {}, {}, {}, {}, {})
                view.show(Library(emptyList(), mapOf("" to 0), 0, 0))
                view.measure(View.MeasureSpec.makeMeasureSpec(c.dp(width), View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(c.dp(height), View.MeasureSpec.EXACTLY))
                view.layout(0, 0, c.dp(width), c.dp(height))
                fun fits(desc: String) {
                    val control = flatten(view).first { it.contentDescription == desc }
                    val bounds = android.graphics.Rect(0, 0, control.width, control.height)
                    view.offsetDescendantRectToMyCoords(control, bounds)
                    check(control.isClickable && control.visibility == View.VISIBLE)
                    check(bounds.height() > 0 && bounds.top >= 0 && bounds.bottom <= view.height)
                    check(bounds.width() > 0 && bounds.left >= 0 && bounds.right <= view.width)
                    if (control is TextView) check(control.lineCount == 1 && control.layout.height <= control.height)
                }
                fits("新建备忘录")
                view.drawer(true, false)
                fits("新建文件夹")
            }
        }
    }

    private fun library() {
        check(!app.settings.configured)
        launch()
        val mode = targetContext.getSystemService(UiModeManager::class.java)
        val original = targetContext.dark
        fun theme(dark: Boolean) {
            if (Build.VERSION.SDK_INT < 31 || main.dark == dark) return
            mode.setApplicationNightMode(if (dark) UiModeManager.MODE_NIGHT_YES else UiModeManager.MODE_NIGHT_NO)
            until("theme") {
                var ready = false
                ui { ready = main.dark == dark && main.window.decorView.width > 0 && main.hasWindowFocus() }
                ready
            }
            SystemClock.sleep(500)
        }
        AccountEndpoint().use { service ->
            try {
                var start = ""
                ui { start = app.loginUrl(service.root, true) }
                callback(service.issue(start, "preview"))
                until("preview account") { app.space.account?.id == "preview" && app.status == "已同步" }
                ui { app.pause(true) }
                val dao = app.space.dao
                check(dao.library(LibraryFilter()).rows.isEmpty())
                val now = System.currentTimeMillis()
                fun seed(name: String, summary: String, folder: String = "", pinned: Boolean = false,
                         check: Boolean = false, done: Boolean = false, deleted: Boolean = false): Note {
                    val item = Note(folder = folder, pinned = pinned, deleted = deleted,
                        updatedAt = now - dao.list(false, null, "").size * 86400000L,
                        blocks = listOf(Block(type = "title", runs = listOf(Run(name))),
                            Block(type = if (check) "check" else "text", checked = done, runs = listOf(Run(summary)))))
                    dao.save(item, item)
                    return item
                }
                val route = seed("周末骑行路线", "给车灯充电，检查轮胎", "骑行", pinned = true, check = true)
                seed("阳台上的小花园", "薄荷适合放在有晨光的位置", "园艺")
                seed("面包实验手记", "冷藏发酵一晚，早上再整形", "烘焙")
                seed("春日书单", "去图书馆取预约的书", "阅读", check = true)
                seed("城市漫步", "从美术馆出发，沿河走到旧码头", "随想")
                seed("露营装备清单", "收好天幕和防潮垫", "户外", check = true, done = true)
                seed("明信片的背面", "星期六的海风，和一张旧车票")
                seed("午后录音", "整理窗外的鸟鸣和雨声", "声音", check = true)
                seed("纸飞机草稿", "折线留出一点余量", deleted = true)
                check(dao.editFolder(null, "灵感") == null)
                ui { main.onChange() }
                theme(false)
                shown("周末骑行路线")
                capture("light")
                swipeDrawer(true)
                capture("drawer")
                swipeDrawer(false)
                tapLabel("待办")
                shown("给车灯充电，检查轮胎")
                capture("tasks")
                click("标为已完成")
                until("task not checked") { Note.read(dao.get(route.id)!!.body).blocks[1].checked }
                val editor = open("给车灯充电，检查轮胎")
                ui { check(editor.blocks[1].checked && editor.selectionStart == editor.blocks.start(1)) }
                click("完成")
                click("新建待办")
                fillPrompt("待办内容", "把地图存到本机", "添加")
                shown("把地图存到本机")
                tapLabel("备忘")
                click("打开侧栏")
                SystemClock.sleep(350)
                click("新建文件夹")
                fillPrompt("文件夹名称", "车票收藏", "创建")
                until("folder not created") { "车票收藏" in dao.folders() }
                shown("0 条备忘")
                click("打开侧栏")
                SystemClock.sleep(350)
                ui { check(views().first { it.contentDescription == "车票收藏，0" }.performLongClick()) }
                fillPrompt("文件夹名称", "旅行手帐", "保存")
                until("folder not renamed") { "旅行手帐" in dao.folders() && "车票收藏" !in dao.folders() }
                ui { @Suppress("DEPRECATION") main.onBackPressed() }
                SystemClock.sleep(350)
                ui { check(!page().drawerOpen) }
                ui { @Suppress("DEPRECATION") main.onBackPressed() }
                shown("周末骑行路线")
                ui { views().filterIsInstance<EditText>().single().setText("花园") }
                shown("1 条备忘")
                click("清空搜索")
                shown("9 条备忘")
                largerTypeLayouts()
                open("阳台上的小花园")
                click("移到文件夹")
                until("move picker") { node("旅行手帐")?.performAction(AccessibilityNodeInfo.ACTION_CLICK) == true }
                until("move saved") { dao.list(false, "旅行手帐", "花园").size == 1 }
                click("完成")
                shown("9 条备忘")
                check(dao.library(LibraryFilter()).folders["园艺"] == 0)
                if (Build.VERSION.SDK_INT >= 31) {
                    theme(true)
                    shown("周末骑行路线")
                    capture("dark")
                    click("打开侧栏")
                    capture("drawer-dark")
                    click("关闭侧栏")
                }
            } finally {
                theme(original)
                ui { if (app.space.account?.root == service.root) app.signOut() }
            }
        }
    }

    private fun historyData() {
        val db = androidx.room.Room.inMemoryDatabaseBuilder(targetContext, FinchDatabase::class.java).build()
        try {
            val dao = db.notes()
            val source = Note(rev = 7, blocks = listOf(Block(runs = listOf(Run("原文", true, "s")))))
            dao.pull(listOf(source), 1)
            val id = source.id
            var note = source
            for (i in 1..32) {
                val edit = note.copy(blocks = listOf(note.blocks.first().copy(runs = listOf(Run("原文" + "续".repeat(i))))))
                note = dao.save(note, edit)
            }
            check(dao.versions(id).size == 1)
            val before = note
            val frozen = requireNotNull(dao.prepare(id))
            val original = requireNotNull(dao.restore(id, dao.versions(id).single().key))
            check(original.blocks == source.blocks && original.rev == 7L)
            check(dao.get(id)?.flight == frozen)
            check(dao.versions(id).size == 2)
            note = requireNotNull(dao.restore(id, dao.versions(id).first().key))
            check(note.blocks == before.blocks)
            for (i in 1..24) note = dao.save(note, note.copy(blocks = listOf(Block(runs = listOf(Run(i.toString()))))))
            check(dao.versions(id).size == 20)
            val prior = note
            dao.save(note, note.copy(deleted = true))
            check(Note.read(dao.version(id, dao.versions(id).first().key)!!.body).blocks == prior.blocks)
            check(dao.restore(id, dao.versions(id).first().key) == null)
        } finally { db.close() }
    }

    private fun tapDialog(text: String) {
        until("option unavailable") { node(text)?.performAction(AccessibilityNodeInfo.ACTION_CLICK) == true }
        SystemClock.sleep(250)
    }

    private fun swipeCard(title: String, right: Boolean) {
        ui {
            var card: View = views().filterIsInstance<TextView>().first { it.text.toString() == title }
            while (card !is CardSwipe) card = card.parent as View
            val time = SystemClock.uptimeMillis()
            for (i in 0..10) {
                val action = if (i == 0) MotionEvent.ACTION_DOWN else if (i == 10) MotionEvent.ACTION_UP else MotionEvent.ACTION_MOVE
                val dx = if (right) .042f else -.042f
                val e = MotionEvent.obtain(time, time + i*18, action, card.width * (.5f + dx*i), card.height*.5f, 0)
                card.dispatchTouchEvent(e)
                e.recycle()
            }
        }
        SystemClock.sleep(350)
    }

    private fun testReceive(space: Workspace) {
        val appId = targetContext.packageName
        uiAutomation.executeShellCommand("am broadcast -n $appId.test/plus.aimo.jotfinch.SampleGrant").use {
            android.os.ParcelFileDescriptor.AutoCloseInputStream(it).readBytes()
        }
        val uris = ArrayList(listOf(1,2).map { android.net.Uri.parse("content://$appId.test.test-images/$it.png") })
        val files = uris.map { targetContext.contentResolver.openInputStream(it)!!.use { stream -> stream.readBytes() } }
        try {
            check(runCatching {
                Incoming.read(Intent(Intent.ACTION_SEND).setType("image/png")
                    .putExtra(Intent.EXTRA_STREAM, android.net.Uri.parse("file:///invalid")))
            }.isFailure)
            val raw = Intent(Intent.ACTION_SEND).setType("text/plain")
                .putExtra(Intent.EXTRA_TEXT,"https://example.org/path")
            check(Incoming.read(raw).text == "https://example.org/path")
            val marker = "图片分享" + uid().take(8)
            val request = Intent(targetContext, ShareActivity::class.java).apply {
                action = Intent.ACTION_SEND_MULTIPLE
                type = "image/png"
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                putExtra(Intent.EXTRA_TEXT, marker)
                putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
            }
            val input = Incoming.read(request)
            val before = space.dao.media().size
            check(runCatching { space.importShare(targetContext, input.copy(files = uris +
                android.net.Uri.parse("file:///invalid")), "", null) }.isFailure)
            check(space.dao.media().size == before && space.dao.list(false,null,marker).isEmpty())
            val staged = space.stageImages(targetContext,uris,true)
            check(staged.size == 2)
            staged.forEach { space.file(it.id).delete() }
            targetContext.startActivity(request)
            until("share confirmation screen") {
                var ready = false
                ui { ready = inbound?.hasWindowFocus() == true }
                ready
            }
            val screen = requireNotNull(inbound)
            fun controls() = flatten(screen.window.decorView)
            fun ready() = controls().filterIsInstance<TextView>().first { it.text.toString() == "确认保存" }
            SystemClock.sleep(450)
            ui {
                val account = controls().filterIsInstance<Spinner>().first()
                check(account.selectedItemPosition == 0 && account.count == 2)
                account.setSelection(1)
            }
            SystemClock.sleep(500)
            check(space.dao.list(false, null, marker).isEmpty())
            ui { check(ready().isEnabled && ready().performClick()) }
            until("confirmed import") { space.dao.list(false,null,marker).size == 1 }
            val item = space.dao.list(false,null,marker).single()
            val note = Note.read(space.dao.get(item.id)!!.body)
            val images = note.blocks.mapNotNull { it.attachmentId }
            check(images.size == 2 && images[0] != images[1])
            for (i in 0..1) check(files[i].contentEquals(space.file(images[i]).readBytes()))
            val archive = space.makeArchive(targetContext.cacheDir, item.id)
            try {
                java.util.zip.ZipFile(archive).use { zip ->
                    check(zip.size() == 3)
                    for (i in 0..1) {
                        val bytes = zip.getInputStream(zip.getEntry("images/picture-" + (i+1) + ".png")).use { it.readBytes() }
                        check(files[i].contentEquals(bytes))
                    }
                }
            } finally { archive.delete() }
            val copy = targetContext.clipboardImage(space.file(images[0]),"image/png")
            check(copy.scheme == "content" && copy.authority == "$appId.images")
            check(targetContext.contentResolver.openInputStream(copy)!!.use { it.readBytes() }.contentEquals(files[0]))
            check(runCatching { FileProvider.getUriForFile(targetContext,"$appId.images", space.file(images[0])) }.isFailure)
            val destination = File(targetContext.cacheDir,"clipboard/test-" + uid() + ".png")
            val writeTo = FileProvider.getUriForFile(targetContext,"$appId.images",destination)
            try {
                targetContext.writeDocument(space.file(images[0]),writeTo)
                check(destination.readBytes().contentEquals(files[0]))
            } finally { destination.delete() }
            val picture = open(marker)
            ui { picture.imageClick(images[0]) }
            tapDialog("放大")
            tapDialog("缩小")
            tapDialog("关闭")
            click("完成")
            val single = Incoming.read(Intent(Intent.ACTION_SEND).setType("image/png")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION).putExtra(Intent.EXTRA_STREAM,uris.first()))
            val appended = space.importShare(targetContext, single, note.folder, note.id)
            check(appended.id == note.id && appended.blocks.count { it.type == "image" } == 3)
            check(space.dao.versions(note.id).isNotEmpty())
            val unavailable = Note(blocks = listOf(Block(type = "image",attachmentId = uid())))
            space.dao.save(unavailable, unavailable)
            check(runCatching { space.makeArchive(targetContext.cacheDir, unavailable.id) }.exceptionOrNull() is MissingPicture)
        } finally {
            inbound = null
        }
    }

    private fun shareRaces(space: Workspace) {
        val person = requireNotNull(space.account)
        fun sendText(value: String): ShareActivity {
            inbound = null
            targetContext.startActivity(Intent(targetContext, ShareActivity::class.java).apply {
                action = Intent.ACTION_SEND
                type = "text/plain"
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                putExtra(Intent.EXTRA_TEXT, value)
            })
            until("text receiver launch") {
                var ready = false
                ui { ready = inbound?.hasWindowFocus() == true }
                ready
            }
            val screen = requireNotNull(inbound)
            SystemClock.sleep(400)
            ui {
                val account = flatten(screen.window.decorView).filterIsInstance<Spinner>().first()
                check(account.selectedItemPosition == 0 && account.count == 2)
                account.setSelection(1)
            }
            SystemClock.sleep(550)
            return screen
        }
        fun confirm(screen: ShareActivity) {
            ui {
                val button = flatten(screen.window.decorView).filterIsInstance<TextView>().first { it.text.toString() == "确认保存" }
                check(button.isEnabled && button.performClick())
            }
            until("close share") { screen.isFinishing || screen.isDestroyed }
            SystemClock.sleep(450)
        }
        val seed = Note(blocks = listOf(Block(type = "title", runs = listOf(Run("离线中的备忘")))))
        space.dao.save(seed,seed)
        ui { main.onChange() }
        val editor = open("离线中的备忘")
        ui {
            editor.setSelection(editor.length())
            editor.text.append("\n留在原窗口的修改")
        }
        val sharedURL = "https://example.org/path/" + uid()
        val first = sendText(sharedURL)
        ui {
            val picker = flatten(first.window.decorView).filterIsInstance<Spinner>().last()
            picker.setSelection((1 until picker.count).first { picker.getItemAtPosition(it).toString().contains("离线中的备忘") })
        }
        confirm(first)
        val saved = Note.read(space.dao.get(seed.id)!!.body)
        check(saved.blocks.any { it.plain == sharedURL })
        check(saved.blocks.any { it.plain == "留在原窗口的修改" })
        until("original editor receives append") {
            var ok = false
            ui { ok = editor.blocks == saved.blocks }
            ok
        }
        val marker = "过期目标" + uid()
        val second = sendText(marker)
        ui { app.signOut() }
        confirm(second)
        check(app.space.account == null && app.space.dao.list(false,null,marker).isEmpty())
        val archived = Workspace(targetContext,person,null)
        try {
            check(archived.dao.list(false,null,marker).isEmpty())
            check(Note.read(archived.dao.get(seed.id)!!.body) == saved)
        } finally { archived.close() }
    }

    private fun features() {
        check(!app.settings.configured)
        launch()
        AccountEndpoint().use { service ->
            try {
                var start = ""
                ui { start = app.loginUrl(service.root,true) }
                callback(service.issue(start,"features"))
                until("offline workspace") { app.space.account?.id == "features" && app.status == "已同步" }
                ui { app.pause(true) }
                val space = app.space
                val dao = space.dao
                val title = "城市寻访"
                val term = "林中小路"
                val sample = Note(blocks = listOf(Block(type="title", runs=listOf(Run(title)))) +
                    List(12) { Block(runs = listOf(Run("第" + it + "个地点"))) } +
                    Block(runs = listOf(Run(term,true,"l"))))
                val other = Note(blocks = listOf(Block(type="title", runs=listOf(Run("美术馆")))))
                dao.save(other,other)
                dao.save(sample,sample)
                check(dao.editFolder(null,"归档集") == null)
                ui { main.onChange() }
                shown(title)
                sendStatus(1, Bundle().apply { putString("stage","search") })
                ui { views().filterIsInstance<EditText>().single().setText(term) }
                shown("1 条备忘")
                ui {
                    val hits = views().filterIsInstance<TextView>().mapNotNull { it.text as? Spanned }
                    check(hits.any { it.getSpans(0,it.length,BackgroundColorSpan::class.java).isNotEmpty() })
                }
                val field = open(title)
                ui {
                    check(field.selectionStart == field.text.toString().indexOf(term))
                    check(field.text.getSpans(0,field.length(),BackgroundColorSpan::class.java).isNotEmpty())
                    field.text.replace(field.selectionStart,field.length(),"改成新内容")
                }
                until("history") { dao.versions(sample.id).isNotEmpty() }
                click("更多")
                tapDialog("版本历史")
                until("restore preview") {
                    val root = uiAutomation.rootInActiveWindow
                    root != null && root.packageName.toString() == targetContext.packageName &&
                        root.findAccessibilityNodeInfosByText(title).any { it.performAction(AccessibilityNodeInfo.ACTION_CLICK) }
                }
                tapDialog("恢复此版本")
                until("restore") { Note.read(dao.get(sample.id)!!.body).blocks == sample.blocks }
                check(dao.versions(sample.id).size >= 2)
                click("完成")
                click("清空搜索")
                shown("2 条备忘")
                sendStatus(1, Bundle().apply { putString("stage","card actions") })
                swipeCard(title,true)
                check(dao.get(sample.id)!!.pinned)
                swipeCard(title,false)
                check(dao.get(sample.id)!!.deleted)
                click("打开侧栏")
                SystemClock.sleep(400)
                click("最近删除，1")
                SystemClock.sleep(400)
                open(title)
                tapLabel("恢复此笔记")
                shown("最近删除为空")
                ui { @Suppress("DEPRECATION") main.onBackPressed() }
                shown("2 条备忘")
                ui {
                    var card: View = views().filterIsInstance<TextView>().first { it.text.toString()==title }
                    while (!card.isLongClickable) card = card.parent as View
                    check(card.performLongClick())
                }
                tapDialog("多选移动")
                click("选择备忘")
                tapLabel("移动 (2)")
                tapDialog("归档集")
                until("batch move") { dao.list(false,"归档集","").size == 2 }
                sendStatus(1, Bundle().apply { putString("stage","share, view and export") })
                testReceive(space)
                sendStatus(1, Bundle().apply { putString("stage","stale account and in-flight edits") })
                shareRaces(space)
                check(service.posts.isEmpty() && service.uploads.isEmpty())
            } finally { ui { if (app.space.account?.root == service.root) app.signOut() } }
        }
    }

    override fun onStart() {
        val result=Bundle()
        try {
            check(targetContext.packageName.endsWith(".debug"))
            waitForIdleSync()
            app=targetContext.applicationContext as FinchApp
            val mode=options.getString("mode") ?: "smoke"
            rejection()
            libraryData()
            historyData()
            migrateLibrary()
            when(mode) {
                "smoke" -> smoke()
                "library" -> library()
                "features" -> features()
                "accounts" -> accounts()
                "prepare","exchange","signout" -> linked(mode)
                else -> error("Unknown mode")
            }
            result.putString("result","passed")
            finish(Activity.RESULT_OK,result)
        } catch (t:Throwable) {
            result.putString("result","failed: "+t.javaClass.simpleName)
            result.putString("where",t.stackTrace.filter { "jotfinch" in it.className }.joinToString { it.methodName+":"+it.lineNumber })
            finish(Activity.RESULT_CANCELED,result)
        }
    }
}
