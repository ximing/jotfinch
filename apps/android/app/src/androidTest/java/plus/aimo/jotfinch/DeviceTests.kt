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
        until("write missing") { app.dao.list(false,null,title).isNotEmpty() }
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

    private fun linked(mode:String) {
        val endpoint=requireNotNull(options.getString("server"))
        require(endpoint.startsWith("http://127.0.0.1:"))
        val input=File(data,"test-input")
        if(input.exists()) {
            val value=input.readText().trim()
            check(input.delete())
            app.settings.update(endpoint,value,false)
        }
        check(app.settings.root==endpoint && app.settings.configured)
        if (mode == "unbind") {
            app.settings.update(endpoint,"",true,true)
            app.getSharedPreferences("sync",0).edit().remove("root").remove("bound").commit()
            check(!app.settings.configured && !app.settings.bound)
            return
        }
        if (mode == "events") {
            launch()
            until("connection not ready") { app.status=="已同步" }
            SystemClock.sleep(2400)
            val probe=Note(blocks=listOf(Block(type="title",runs=listOf(Run("移动端更新测试")))))
            val connection=app.settings.read()
            val start=SystemClock.elapsedRealtime()
            connection.api("notes",Record.make(probe,null).freeze())
            until("incoming change not seen") { app.dao.get(probe.id)!=null }
            sendStatus(1,Bundle().apply { putLong("observedMs",SystemClock.elapsedRealtime()-start) })
            return
        }
        val title=requireNotNull(options.getString("title"))
        val item=requireNotNull(options.getString("item"))
        launch()
        until("test note was not downloaded") { app.dao.list(false,null,title).isNotEmpty() }
        val id=app.dao.list(false,null,title).first { it.title==title }.id
        capture("library")
        val editor=open(title)
        if(mode=="offline") {
            ui {
                app.settings.update(endpoint,"",true)
                app.resetConnection()
                check(editor.blocks.last().type=="check")
                check(editor.blocks.last().runs.any { it.bold })
                editor.setSelection(editor.length())
                editor.text.append("\n")
                editor.text.append(item)
            }
            until("pending write missing") {
                val record=app.dao.get(id)!!
                record.pending && Note.read(record.body).blocks.last().plain==item
            }
            capture("offline")
            click("完成")
            until("local search failed") { app.dao.list(false,null,item).any { it.id==id } }
        } else if(mode=="resume") {
            ui {
                check(app.settings.paused && editor.blocks.count { it.plain==item }==1)
                check(editor.blocks.last().type=="check")
                app.settings.update(endpoint,"",false)
                app.resetConnection()
            }
            until("ack missing") { app.dao.get(id)?.pending==false }
            until("remote edit missing") {
                val note=Note.read(app.dao.get(id)!!.body)
                note.blocks.any { it.checked } && note.blocks.any { it.runs.any { r->r.bold } } &&
                    note.blocks.count { it.plain==item }==1
            }
            capture("online")
        } else if(mode=="restart") {
            ui { check(app.settings.paused && editor.blocks.count { it.plain==item }==1) }
            capture("reopened")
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
            if(mode=="smoke") smoke() else linked(mode)
            result.putString("result","passed")
            finish(Activity.RESULT_OK,result)
        } catch (t:Throwable) {
            result.putString("result","failed: "+t.javaClass.simpleName)
            result.putString("where",t.stackTrace.filter { "jotfinch" in it.className }.joinToString { it.methodName+":"+it.lineNumber })
            finish(Activity.RESULT_CANCELED,result)
        }
    }
}
