package plus.aimo.jotfinch

import android.app.Activity
import android.app.Instrumentation
import android.graphics.Bitmap
import android.graphics.Canvas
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
    private fun capture(name:String) {
        SystemClock.sleep(300)
        ui {
            val view=main.window.decorView
            val image=Bitmap.createBitmap(view.width,view.height,Bitmap.Config.ARGB_8888)
            view.draw(Canvas(image))
            File(data,name + ".png").outputStream().use { image.compress(Bitmap.CompressFormat.PNG,100,it) }
            image.recycle()
        }
    }
    override fun callActivityOnCreate(activity:Activity,state: Bundle?) {
        super.callActivityOnCreate(activity,state)
        if(activity is MainActivity) main=activity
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
                check(b.dao.get(id)==null && b.dao.dirty().isEmpty())
                check(b.dao.cursor()==22L)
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

    override fun onStart() {
        val result=Bundle()
        try {
            check(targetContext.packageName.endsWith(".debug"))
            waitForIdleSync()
            app=targetContext.applicationContext as FinchApp
            val mode=options.getString("mode") ?: "smoke"
            rejection()
            when(mode) {
                "smoke" -> smoke()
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
