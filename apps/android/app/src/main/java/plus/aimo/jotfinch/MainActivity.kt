package plus.aimo.jotfinch

import android.app.*
import android.content.*
import android.graphics.*
import android.net.Uri
import android.os.*
import android.text.*
import android.text.format.DateUtils
import android.view.*
import android.view.inputmethod.InputMethodManager
import android.widget.*
import androidx.core.view.*
import java.text.SimpleDateFormat
import java.util.*

class MainActivity : Activity(), Observer {
    private val app get() = application as FinchApp
    private lateinit var root: FrameLayout
    private lateinit var state: TextView
    private var note: Note? = null
    private var renderedScope = ""
    private var accountPanel: AlertDialog? = null
    private var pickedFor: String? = null
    private var editor: NoteEditor? = null
    private var persisted = false
    private var outstanding = 0
    private var failed = false
    private var generation = 0
    private var group: String? = null
    private var trash = false
    private var query = ""
    private var folders = listOf<String>()
    private var list: ListView? = null
    private var first = 0
    private var top = 0
    private lateinit var filters: LinearLayout
    private lateinit var empty: TextView
    private val adapter by lazy { NoteAdapter(this, ::actions) { open(it) } }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window,false)
        WindowCompat.getInsetsController(window,window.decorView).apply {
            isAppearanceLightStatusBars = !dark
            isAppearanceLightNavigationBars = !dark
        }
        root = FrameLayout(this)
        setContentView(root)
        ViewCompat.setOnApplyWindowInsetsListener(root) { view, insets ->
            val pads = insets.getInsets(WindowInsetsCompat.Type.systemBars() or
                WindowInsetsCompat.Type.ime() or WindowInsetsCompat.Type.displayCutout())
            view.setPadding(pads.left,pads.top,pads.right,pads.bottom)
            insets
        }
        renderedScope = app.space.id
        val restored = savedInstanceState?.takeIf { it.getString("space")==renderedScope }
        group = restored?.getString("group")
        trash = restored?.getBoolean("trash") ?: false
        query = restored?.getString("query") ?: ""
        first = restored?.getInt("first") ?: 0
        top = restored?.getInt("top") ?: 0
        home()
        restored?.getString("id")?.let { open(it, restored.getInt("caret")) }
        receiveLogin(intent)
    }
    override fun onNewIntent(incoming: Intent) {
        super.onNewIntent(incoming)
        receiveLogin(incoming)
    }
    private fun receiveLogin(incoming: Intent) {
        if (incoming.action != Intent.ACTION_VIEW) return
        val value = incoming.dataString
        incoming.data = null
        setIntent(Intent(this, MainActivity::class.java))
        if (value != null) app.callback(value)
    }
    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putString("space",renderedScope)
        outState.putString("id",note?.id)
        outState.putInt("caret",editor?.selectionStart ?: 0)
        outState.putString("group",group)
        outState.putBoolean("trash",trash)
        outState.putString("query",query)
        outState.putInt("first",list?.firstVisiblePosition ?: first)
        outState.putInt("top",list?.getChildAt(0)?.top ?: top)
    }
    override fun onStart() {
        super.onStart()
        if (renderedScope != app.space.id) onAccountChanged()
        app.foreground(this)
        onChange()
    }
    override fun onLoginMessage(message: String) = toast(message)
    override fun onAccountChanged() {
        renderedScope = app.space.id
        accountPanel?.dismiss()
        accountPanel = null
        pickedFor = null
        group = null
        trash = false
        first = 0
        top = 0
        query = ""
        folders = emptyList()
        failed = false
        outstanding = 0
        adapter.show(emptyList())
        home()
    }
    override fun onStop() { app.background(this); super.onStop() }

    @Deprecated("Native activity navigation")
    override fun onBackPressed() {
        when {
            failed -> toast("尚未保存，请复制内容或重试")
            editor != null -> home()
            query.isNotEmpty() -> { query = ""; home() }
            group != null || trash -> { group = null;trash=false;home() }
            else -> finish()
        }
    }

    private fun toast(message:String) = Toast.makeText(this,message,Toast.LENGTH_SHORT).show()
    private fun hideKeyboard() = getSystemService(InputMethodManager::class.java)
        .hideSoftInputFromWindow(root.windowToken,0)
    private fun syncText():TextView {
        state = label("",13f,dim).one().apply {
            gravity=Gravity.CENTER
            pad(8)
            background=tap()
            setOnClickListener { settings() }
            maxWidth=dp(145)
            contentDescription=if (app.space.account==null) "统一登录" else "账号与同步"
        }
        onSyncStatus(app.status)
        return state
    }
    override fun onSyncStatus(status: String) {
        if (!::state.isInitialized) return
        state.text = when {
            failed -> "保存失败 · 请复制"
            outstanding > 0 -> "正在保存…"
            app.space.account == null && status=="仅保存在本机" && editor==null -> "统一登录"
            else -> status
        }
        val entry = state.text == "统一登录" || app.settings.expired
        state.setTextColor(when { failed -> Color.rgb(196,79,50); entry -> accent; else -> dim })
        state.background=tap(if (entry) honey else Color.TRANSPARENT,22)
    }
    override fun onWriteError() {
        failed = true
        onSyncStatus(app.status)
        toast("本机存储异常，请保留并复制正在编辑的内容")
    }

    private fun home() {
        if (failed) { toast("本机写入失败，请先复制内容"); return }
        hideKeyboard()
        generation++
        editor=null
        note=null
        root.removeAllViews()
        val screen = column()
        val header = row().apply {
            pad(19,7)
            val user=app.space.account
            item(column().apply {
                item(label("备忘录",30f,ink,true),MATCH)
                item(label(user?.let { it.name.ifBlank { it.email } } ?: "本机空间",12f,dim).one(),MATCH)
            },0,62,1f)
            item(syncText(),WRAP,44)
            item(icon(Glyph.CLOUD,"同步设置",accent) { settings() },42,44)
        }
        val search = row().apply {
            background=shape(muted)
            pad(12)
            item(GlyphView(this@MainActivity,Glyph.SEARCH,dim,20),24,36)
            item(EditText(this@MainActivity).apply {
                setSingleLine()
                setHintTextColor(dim)
                setTextColor(ink)
                textSize=16f
                hint="搜索笔记和文件夹"
                setText(query)
                setBackgroundColor(Color.TRANSPARENT)
                pad(8)
                addTextChangedListener(object : TextWatcher {
                    override fun beforeTextChanged(s:CharSequence,start:Int,count:Int,after:Int) {}
                    override fun onTextChanged(s:CharSequence,start:Int,before:Int,count:Int) {
                        query=s.toString()
                        first=0
                        refresh(true)
                    }
                    override fun afterTextChanged(s:Editable) {}
                })
                setOnEditorActionListener { _,_,_-> hideKeyboard();true }
            },0,45,1f)
        }
        screen.item(header,MATCH)
        screen.item(column().apply { pad(18);item(search,MATCH) },MATCH)
        filters=row().apply { pad(18,13) }
        screen.item(strip(filters),MATCH)
        val view = ListView(this).apply {
            divider = null
            isVerticalScrollBarEnabled = false
            setPadding(dp(17),0,dp(17),dp(104))
            clipToPadding=false
            adapter = this@MainActivity.adapter
            setSelector(android.R.color.transparent)
        }
        list=view
        val frame=FrameLayout(this)
        empty=label("",16f,dim).apply {
            gravity=Gravity.CENTER
            setLineSpacing(dp(8).toFloat(),1f)
        }
        frame.addView(empty)
        frame.addView(view)
        view.emptyView=empty
        screen.item(frame,MATCH,0,1f)
        root.addView(screen)
        val compose = icon(Glyph.WRITE,"新建备忘录",Color.rgb(54,40,12),27) {
            openEditor(Note(folder=group.orEmpty()),false)
        }.apply {
            background=tap(Color.rgb(255,199,71),29)
            elevation=dp(5).toFloat()
        }
        root.addView(compose,FrameLayout.LayoutParams(dp(58),dp(58),Gravity.BOTTOM or Gravity.END).apply {
            bottomMargin=dp(22);marginEnd=dp(22)
        })
        refresh(true)
        app.trigger()
    }

    private fun refresh(restore: Boolean = false) {
        val seq=++generation
        val needle=query.trim()
        val filter=group
        val deleted=trash
        app.io({ dao.folders() to dao.list(deleted,filter,needle) }) { (groups,data) ->
            if (generation != seq || list == null || isDestroyed) return@io
            folders=groups
            filters.removeAllViews()
            fun add(title:String,value:String?,bin:Boolean=false) {
                val active=trash==bin && group==value
                filters.item(chip(title,active) {
                    group=value;trash=bin;first=0;top=0
                    refresh(true)
                })
                filters.item(Space(this),8)
            }
            add("全部",null)
            groups.forEach { add(it,it) }
            add("未分类","")
            add("最近删除",null,true)
            empty.text = when {
                query.isNotBlank() -> "没有找到匹配的笔记"
                trash -> "最近删除为空"
                else -> "从一条备忘录开始\n点右下角，随手记下想法"
            }
            adapter.show(data)
            if (restore) list?.setSelectionFromTop(first,top)
        }
    }

    private fun open(id:String,caret:Int=0) {
        app.io({ dao.get(id)?.let { Note.read(it.body) } }) {
            if (it != null && !isDestroyed) openEditor(it,true,caret)
        }
    }
    private fun openEditor(initial:Note,existing:Boolean,caret:Int=0) {
        list?.let { first=it.firstVisiblePosition;top=it.getChildAt(0)?.top ?: 0 }
        list=null
        generation++
        note=initial
        persisted=existing
        root.removeAllViews()
        val screen=column()
        val header=row().apply {
            pad(8,4)
            item(icon(Glyph.BACK,"返回",accent) { home() },46,48)
            item(syncText(),0,48,1f)
            item(icon(Glyph.UNDO,"撤销") { editor?.undo() },43,48)
            item(icon(Glyph.REDO,"重做") { editor?.undo(true) },43,48)
            item(icon(Glyph.MORE,"更多") { actions(requireNotNull(note).id) },44,48)
        }
        screen.item(header,MATCH)
        screen.item(label(date(initial.updatedAt,true),13f,dim).apply {gravity=Gravity.CENTER},MATCH,30)
        val field=NoteEditor(this,app)
        editor=field
        field.load(initial.blocks,caret)
        field.changed = { blocks ->
            val current=note
            if (current != null) save(current,current.copy(blocks=blocks))
        }
        field.imageClick = { id ->
            app.io({ sampledImage(file(id).path,2048) }) { bitmap ->
                if(bitmap==null) toast("图片尚未下载") else
                    AlertDialog.Builder(this).setView(ImageView(this).apply {
                        adjustViewBounds=true
                        setImageBitmap(bitmap)
                    }).setPositiveButton("关闭",null).show()
            }
        }
        screen.item(field,MATCH,0,1f)
        if (initial.deleted) {
            field.isEnabled=false
            screen.item(chip("恢复此笔记",true) { val n=note!!;save(n,n.copy(deleted=false),true) },MATCH,54)
        } else {
            val toolbar=row().apply {
                pad(10,3)
                setBackgroundColor(card)
                item(label("Aa",20f,ink,true).apply {
                    gravity=Gravity.CENTER; background=tap()
                    contentDescription="格式"
                    setOnClickListener { format(it,field) }
                },0,48,1f)
                item(icon(Glyph.CHECK,"清单") { field.kind("check") },0,48,1f)
                item(icon(Glyph.LIST,"列表") { anchor ->
                    menu(anchor,listOf("无序列表","有序列表","普通段落")) { field.kind(listOf("bullet","ordered","text")[it]) }
                },0,48,1f)
                item(icon(Glyph.PHOTO,"添加图片") {
                    pickedFor=app.space.id
                    startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type="image/*"
                        putExtra(Intent.EXTRA_MIME_TYPES,arrayOf("image/png","image/jpeg","image/webp"))
                    },44)
                },0,48,1f)
                item(icon(Glyph.FOLDER,"移到文件夹") { move(note!!) },0,48,1f)
                item(icon(Glyph.DONE,"完成",accent) { home() },0,48,1f)
            }
            screen.item(toolbar,MATCH)
        }
        root.addView(screen)
        if(!existing) field.post {
            field.requestFocus()
            getSystemService(InputMethodManager::class.java).showSoftInput(field,InputMethodManager.SHOW_IMPLICIT)
        }
    }

    private fun save(old:Note,next:Note,leave:Boolean=false) {
        if (renderedScope != app.space.id) return
        val current=next.copy(updatedAt=System.currentTimeMillis())
        if (note?.id == old.id) {
            note=current
            if (!persisted && current.empty) { if(leave) home();return }
            persisted=true
        }
        outstanding++
        onSyncStatus(app.status)
        app.io({ dao.save(old,current) }) { stored ->
            outstanding--
            failed=false
            if (note == current) {
                note=stored
                if (current.blocks != stored.blocks) editor?.load(stored.blocks)
            }
            if (leave && note?.id == old.id) home()
            else if (list != null) refresh()
            app.trigger(true)
        }
    }

    override fun onChange(copies:Map<String,String>,media:Boolean) {
        if (copies.isNotEmpty()) toast("两个版本均已保留，请查看冲突副本")
        val current=note
        if (current == null) { if(list != null) refresh();return }
        if (media) editor?.imagesUpdated()
        val id=copies[current.id] ?: current.id
        app.io({ dao.get(id)?.let { Note.read(it.body) } }) { newer ->
            val field=editor ?: return@io
            if (newer == null || note != current || outstanding != 0 || failed) return@io
            if (field.composing) {
                field.postDelayed({ if (isStarted()) onChange(copies,media) },500)
                return@io
            }
            if (newer.deleted != current.deleted) { home();return@io }
            note=newer
            if (field.blocks != newer.blocks) field.load(newer.blocks)
        }
    }
    private fun isStarted()=app.observer===this && !isDestroyed

    private fun menu(anchor:View,choices:List<String>,action:(Int)->Unit) {
        PopupMenu(this,anchor).apply {
            choices.forEachIndexed { index,label -> menu.add(0,index,0,label) }
            setOnMenuItemClickListener { action(it.itemId);true }
            show()
        }
    }
    private fun format(anchor:View,field:NoteEditor) {
        val style=field.activeStyle()
        menu(anchor,listOf("大标题","小标题","正文",if(style.bold) "取消加粗" else "加粗","小号字","标准字","大号字")) { index ->
            when(index) {
                in 0..2 -> field.kind(listOf("title","heading","text")[index])
                3 -> field.format { it.copy(bold=!style.bold) }
                else -> field.format { it.copy(size=listOf("s","m","l")[index-4]) }
            }
        }
    }

    private fun actions(id:String) {
        fun show(n:Note) {
            val options=if(n.deleted) arrayOf("恢复笔记") else
                arrayOf(if(n.pinned) "取消置顶" else "置顶","移到文件夹","移到最近删除")
            val owner=app.space
            AlertDialog.Builder(this).setItems(options) { _, index ->
                if (owner !== app.space) return@setItems
                when {
                    n.deleted -> save(n,n.copy(deleted=false),true)
                    index==0 -> save(n,n.copy(pinned=!n.pinned))
                    index==1 -> move(n)
                    else -> save(n,n.copy(deleted=true),true)
                }
            }.show()
        }
        val current=note
        if(current?.id == id) show(current)
        else app.io({ dao.get(id)?.let { Note.read(it.body) } }) { it?.let(::show) }
    }

    private fun move(n:Note) {
        val owner=app.space
        val names=listOf("新建文件夹…","未分类")+folders
        AlertDialog.Builder(this).setTitle("移到文件夹").setItems(names.toTypedArray()) { _,i ->
            if (owner !== app.space) return@setItems
            if (i==0) {
                val input=EditText(this).apply { setSingleLine();hint="文件夹名称";filters=arrayOf(InputFilter.LengthFilter(60)) }
                AlertDialog.Builder(this).setTitle("新建文件夹").setView(input).setPositiveButton("保存") { _,_ ->
                    if (owner !== app.space) return@setPositiveButton
                    input.text.toString().trim().takeIf { it.isNotEmpty() }?.let { save(n,n.copy(folder=it)) }
                }.setNegativeButton("取消",null).show()
            } else save(n,n.copy(folder=if (i==1) "" else names[i]))
        }.show()
    }

    private fun settings() {
        if (failed) { toast("请先复制尚未保存的内容"); return }
        val config=app.settings
        val account=app.space.account
        val server=EditText(this).apply {
            setSingleLine()
            inputType=InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            setText(config.root)
            textSize=15f
            importantForAutofill=View.IMPORTANT_FOR_AUTOFILL_NO
            isSaveEnabled=false
        }
        val body=column().apply {
            pad(24,16)
            if (account==null) {
                item(label("本机空间",18f,ink,true),MATCH)
                item(label("登录后可在手机、Mac 和网页之间同步。本机笔记独立保留，不会自动上传。",14f,dim).apply { pad(0,10) },MATCH)
                item(label("服务地址",13f,dim),MATCH)
                item(server,MATCH,48)
            } else {
                item(label(account.name.ifBlank { "个人空间" },20f,ink,true),MATCH)
                item(label(account.email,15f),MATCH)
                item(label(account.root,13f,dim).apply { pad(0,8) },MATCH)
                if (config.expired) item(label("会话已失效。离线内容已保留，重新登录后继续同步。",14f,accent),MATCH)
                else item(Switch(this@MainActivity).apply {
                    text="暂停同步"
                    isChecked=config.paused
                    setOnCheckedChangeListener { _,paused -> app.pause(paused) }
                },MATCH,54)
                item(label("切换或退出后，本账号的离线资料会保留在此设备，重新登录相同账号即可继续。",13f,dim),MATCH)
            }
        }
        val title = when {
            account == null -> "统一登录"
            config.expired -> "重新登录"
            else -> "切换账号"
        }
        val dialog=AlertDialog.Builder(this).setTitle(if(account==null) "随处记录" else "账号与同步")
            .setView(ScrollView(this).apply { addView(body) }).setPositiveButton(title,null)
            .setNegativeButton("取消",null)
        if(account!=null) dialog.setNeutralButton("退出登录") { _,_ -> app.signOut() }
        val panel=dialog.show()
        accountPanel=panel
        panel.getButton(DialogInterface.BUTTON_POSITIVE).setOnClickListener {
            val root=server.text.toString().trim().trimEnd('/')
            if (!validRoot(root)) {
                server.error="请输入 HTTPS 服务根地址"
                return@setOnClickListener
            }
            val switch=account!=null && !config.expired
            panel.dismiss()
            if (switch) app.signOut()
            try {
                val target=Uri.parse(app.loginUrl(root,switch))
                startActivity(Intent(Intent.ACTION_VIEW,target).addCategory(Intent.CATEGORY_BROWSABLE))
            } catch (_: Exception) { toast("无法启动登录，请检查系统浏览器") }
        }
    }

    @Deprecated("Document picker")
    override fun onActivityResult(requestCode:Int,resultCode:Int,data:Intent?) {
        super.onActivityResult(requestCode,resultCode,data)
        val uri=data?.data ?: return
        val field=editor ?: return
        if(requestCode!=44 || resultCode!=RESULT_OK || pickedFor != app.space.id) return
        pickedFor=null
        app.io({ runCatching { importImage(uri) }.getOrNull() }) { id ->
            if (id == null) toast("请选择 10 MiB 内的 PNG、JPEG 或 WebP 图片")
            else if (field === editor) field.insertImage(id)
        }
    }
    private fun Workspace.importImage(uri:Uri):String {
        require(uri.scheme=="content")
        val id=uid()
        val file=file(id)
        try {
            requireNotNull(contentResolver.openInputStream(uri)).use { input ->
                file.outputStream().use { input.limitedCopy(it) }
            }
            val options=BitmapFactory.Options().apply { inJustDecodeBounds=true }
            BitmapFactory.decodeFile(file.path,options)
            require(options.outWidth>0 && options.outHeight>0 && options.outMimeType in
                setOf("image/png","image/jpeg","image/webp"))
            dao.queue(Media(id, options.outMimeType, true))
            return id
        } catch (e:Exception) {
            file.delete()
            throw e
        }
    }
}

fun date(value:Long,full:Boolean=false):String = SimpleDateFormat(if(full) "M月d日  HH:mm"
    else if(DateUtils.isToday(value)) "HH:mm" else "M月d日",Locale.CHINA).format(Date(value))
