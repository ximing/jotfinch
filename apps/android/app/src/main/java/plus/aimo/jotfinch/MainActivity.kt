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
    private var state: TextView? = null
    private var note: Note? = null
    private var renderedScope = ""
    private var accountPanel: AlertDialog? = null
    private var pickedFor: String? = null
    private var writingFile: String? = null
    private var exporting = false
    private var viewer: Dialog? = null
    private var firstEdit = false
    private var editor: NoteEditor? = null
    private var persisted = false
    private var outstanding = 0
    private var failed = false
    private var generation = 0
    private var filter = LibraryFilter()
    private var folders = listOf<String>()
    private var page: LibraryPage? = null
    private var first = 0
    private var top = 0
    private var panel: AlertDialog? = null
    private val adapter by lazy { NoteAdapter(this, ::actions, { open(it.id, blockId = it.blockId) }, ::checkTask) }

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(newBase.withThemeMode())
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        applyActivityTheme()
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window,false)
        applySystemBars()
        root = FrameLayout(this)
        setContentView(root)
        ViewCompat.setOnApplyWindowInsetsListener(root) { view, insets ->
            val pads = insets.getInsets(WindowInsetsCompat.Type.systemBars() or
                WindowInsetsCompat.Type.ime() or WindowInsetsCompat.Type.displayCutout())
            view.setPadding(pads.left,pads.top,pads.right,pads.bottom)
            insets
        }
        adapter.swipe = ::swipe
        adapter.select = ::toggleSelection
        renderedScope = app.space.id
        val restored = savedInstanceState?.takeIf { it.getString("space")==renderedScope }
        pickedFor = restored?.getString("pickedFor")
        writingFile = restored?.getString("writingFile")
        filter = LibraryFilter(
            Section.entries.firstOrNull { it.name == restored?.getString("section") } ?: Section.ALL,
            restored?.getString("folder"),
            restored?.getBoolean("tasks") ?: false,
            restored?.getString("query").orEmpty()
        )
        adapter.selection = restored?.getStringArrayList("selection")?.toSet()
        first = restored?.getInt("first") ?: 0
        top = restored?.getInt("top") ?: 0
        home()
        if (restored?.getBoolean("drawer") == true) page?.drawer(true, false)
        restored?.getString("id")?.let { open(it, restored.getInt("caret"), scrollY = restored.getInt("editorScroll")) }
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
        outState.putString("pickedFor",pickedFor)
        outState.putString("writingFile",writingFile)
        outState.putString("id",note?.id)
        outState.putInt("caret",editor?.selectionStart ?: 0)
        outState.putInt("editorScroll",editor?.scrollY ?: 0)
        adapter.selection?.let { outState.putStringArrayList("selection", ArrayList(it)) }
        outState.putString("folder",filter.folder)
        outState.putString("section",filter.section.name)
        outState.putBoolean("tasks",filter.tasks)
        outState.putBoolean("drawer",page?.drawerOpen == true)
        outState.putString("query",filter.query)
        outState.putInt("first",page?.list?.firstVisiblePosition ?: first)
        outState.putInt("top",page?.list?.getChildAt(0)?.top ?: top)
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
        viewer?.dismiss()
        viewer = null
        writingFile?.takeIf { it.endsWith(".zip") }?.let { java.io.File(cacheDir,it).delete() }
        writingFile = null
        exporting = false
        panel?.dismiss()
        panel = null
        filter = LibraryFilter()
        adapter.selection = null
        first = 0
        top = 0
        folders = emptyList()
        failed = false
        outstanding = 0
        adapter.show(emptyList())
        home()
    }
    override fun onStop() { app.background(this); super.onStop() }
    override fun onDestroy() {
        viewer?.dismiss()
        panel?.dismiss()
        accountPanel?.dismiss()
        super.onDestroy()
    }

    @Deprecated("Native activity navigation")
    override fun onBackPressed() {
        when {
            failed -> toast("尚未保存，请复制内容或重试")
            editor != null -> home()
            page?.drawerOpen == true -> page?.drawer(false)
            adapter.selection != null -> endSelection()
            filter.query.isNotEmpty() -> select(filter.copy(query = ""))
            filter != LibraryFilter() -> select(LibraryFilter())
            else -> finish()
        }
    }

    private fun toast(message:String) = Toast.makeText(this,message,Toast.LENGTH_SHORT).show()
    private fun hideKeyboard() = getSystemService(InputMethodManager::class.java)
        .hideSoftInputFromWindow(root.windowToken,0)
    private fun syncText():TextView {
        val label = label("",13f,dim).one().apply {
            gravity=Gravity.CENTER
            pad(8)
            background=tap()
            setOnClickListener { settings() }
            maxWidth=dp(145)
            contentDescription=if (app.space.account==null) "统一登录" else "账号与同步"
        }
        state = label
        onSyncStatus(app.status)
        return label
    }
    override fun onSyncStatus(status: String) {
        val state = state ?: return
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
        editor = null
        note = null
        state = null
        root.removeAllViews()
        adapter.show(emptyList())
        val library = LibraryPage(this, adapter, filter, ::select, ::libraryMenu, ::compose,
            { folderDialog() }, ::renameFolder, { hideKeyboard() })
        page = library
        library.endSelection = ::endSelection
        library.moveSelection = ::moveSelection
        library.selection(adapter.selection?.size)
        root.addView(library)
        refresh(true)
        app.trigger()
    }

    private fun libraryMenu(anchor: View) {
        val account = if (app.space.account == null) "统一登录" else "账号与同步"
        val choices = listOfNotNull(account, "外观主题", "新建文件夹", "搜索", "导出全部备忘为 ZIP",
            if (!filter.trash && !filter.tasks && adapter.count > 0) "多选移动" else null)
        menu(anchor, choices) {
            when (it) {
                0 -> settings()
                1 -> themeDialog()
                2 -> folderDialog()
                3 -> page?.focusSearch()
                4 -> export(null)
                5 -> beginSelection(null)
            }
        }
    }

    private fun applyThemeChoice(mode: ThemeMode) {
        if (failed) { toast("请先复制尚未保存的内容"); return }
        if (mode == themeMode()) return
        setThemeMode(mode)
        panel?.dismiss()
        panel = null
        accountPanel?.dismiss()
        accountPanel = null
        recreate()
    }

    private fun themeDialog() {
        if (failed) { toast("请先复制尚未保存的内容"); return }
        val modes = ThemeMode.entries
        val current = themeMode()
        val labels = modes.map { it.label }.toTypedArray()
        panel = AlertDialog.Builder(this)
            .setTitle("外观主题")
            .setSingleChoiceItems(labels, modes.indexOf(current)) { dialog, which ->
                val chosen = modes[which]
                dialog.dismiss()
                applyThemeChoice(chosen)
            }
            .setNegativeButton("取消", null)
            .show()
    }

    private fun swipe(id: String, pin: Boolean) {
        app.io({
            dao.get(id)?.takeIf { !it.deleted }?.let {
                val before = Note.read(it.body)
                val after = if (pin) before.copy(pinned = !it.pinned) else before.copy(deleted = true)
                dao.save(before, after.copy(updatedAt = System.currentTimeMillis()))
            }
        }) {
            if (!pin && it?.deleted == true) toast("已移到最近删除，可在侧栏恢复")
            refresh()
            app.trigger(true)
        }
    }

    private fun beginSelection(firstId: String?) {
        if (filter.trash || filter.tasks) { toast("请在备忘列表中多选"); return }
        adapter.selection = setOfNotNull(firstId)
        page?.selection(adapter.selection?.size)
    }
    private fun toggleSelection(id: String) {
        val set = adapter.selection ?: return
        adapter.selection = if (id in set) set - id else set + id
        page?.selection(adapter.selection?.size)
    }
    private fun endSelection() {
        adapter.selection = null
        page?.selection(null)
    }
    private fun moveSelection() {
        val owner = app.space
        val ids = adapter.selection?.toList().orEmpty()
        if (ids.isEmpty()) return
        val names = listOf("") + folders
        fun applyMove(folder: String) {
            if (app.space !== owner) return
            app.io({ dao.moveBatch(ids, folder) }) {
                endSelection()
                toast("已移动 " + it + " 条备忘")
                refresh()
                app.trigger(true)
            }
        }
        val options = listOf("新建文件夹…") + names.map { it.ifEmpty { DEFAULT_FOLDER } }
        panel = AlertDialog.Builder(this).setTitle("移动所选备忘").setItems(options.toTypedArray()) { _, i ->
            if (owner !== app.space) return@setItems
            if (i > 0) applyMove(names[i - 1])
            else prompt("新建文件夹", "文件夹名称", "", "创建并移动") { name ->
                folderError(name, folders)?.let { return@prompt it }
                app.io({ dao.editFolder(null, name) }) { error ->
                    if (error == null) applyMove(name) else toast(error)
                }
                null
            }
        }.show()
    }

    private fun select(next: LibraryFilter) {
        if (next.copy(query = "") != filter.copy(query = "")) endSelection()
        first = 0
        top = 0
        filter = next
        page?.update(next)
        refresh(true)
    }

    private var restorePosition = false
    private fun refresh(restore: Boolean = false) {
        val target = page ?: return
        val seq = ++generation
        val active = filter
        restorePosition = restorePosition || restore
        app.io({ dao.library(active) }) { data ->
            if (generation != seq || page !== target || isDestroyed) return@io
            folders = data.folders.keys.filter { it.isNotEmpty() }
            if (active.folder != null && active.folder !in data.folders) {
                select(active.copy(folder = null))
                return@io
            }
            target.show(data)
            if (restorePosition) target.list.setSelectionFromTop(first, top)
            restorePosition = false
        }
    }

    private fun compose() {
        if (filter.trash) return
        val blank = Note(folder = filter.folder.orEmpty(), pinned = filter.pinned)
        if (!filter.tasks) {
            openEditor(blank, false)
            return
        }
        prompt("新建待办", "待办内容", "", "添加") { value ->
            if (value.isBlank()) return@prompt "请输入待办内容"
            if (filter.query.isNotEmpty()) select(filter.copy(query = ""))
            val task = Block(type = "check", runs = listOf(Run(value)))
            save(blank, blank.copy(blocks = listOf(task)))
            null
        }
    }

    private fun checkTask(row: Preview) {
        val blockId = row.blockId ?: return
        app.io({ dao.checkTask(row.id, blockId, !row.checked) }) { found ->
            if (!found) toast("原待办已更改")
            refresh()
            app.trigger(true)
        }
    }

    private fun open(id: String, caret: Int = 0, blockId: String? = null, scrollY: Int = 0) {
        val source = page
        app.io({ dao.get(id)?.let { Note.read(it.body) } }) { entry ->
            if (entry == null || isDestroyed || page !== source) return@io
            val index = entry.blocks.indexOfFirst { it.id == blockId }
            openEditor(entry, true, if (index < 0) caret else entry.blocks.start(index))
            if (filter.query.isNotBlank()) editor?.highlight(filter.query,blockId)
            else if (index >= 0) editor?.apply {
                post { if (this === editor) bringPointIntoView(selectionStart) }
            } else if (scrollY > 0) editor?.apply {
                post { if (this === editor) scrollTo(0, scrollY) }
            }
        }
    }

    private fun openEditor(initial:Note,existing:Boolean,caret:Int=0) {
        if (!restorePosition) page?.list?.let { first=it.firstVisiblePosition;top=it.getChildAt(0)?.top ?: 0 }
        page=null
        hideKeyboard()
        generation++
        note=initial
        persisted=existing
        firstEdit=existing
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
        field.imageClick = { id -> viewPicture(field, id) }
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
        val checkpoint = firstEdit && note?.id == old.id && old.blocks != current.blocks
        if (checkpoint) firstEdit = false
        app.io({ dao.save(old,current,checkpoint) }) { stored ->
            outstanding--
            failed=false
            if (note == current) {
                note=stored
                if (current.blocks != stored.blocks) editor?.load(stored.blocks)
            }
            if (leave && note?.id == old.id) home()
            else if (page != null) refresh()
            app.trigger(true)
        }
    }

    override fun onChange(copies:Map<String,String>,media:Boolean) {
        if (copies.isNotEmpty()) toast("两个版本均已保留，请查看冲突副本")
        val current=note
        if (current == null) { if(page != null) refresh();return }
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
                listOfNotNull(if(n.pinned) "取消置顶" else "置顶", "移到文件夹", "移到最近删除",
                    "版本历史", "导出 Markdown 和图片", if (page != null && !filter.tasks) "多选移动" else null).toTypedArray()
            val owner=app.space
            panel = AlertDialog.Builder(this).setItems(options) { _, index ->
                if (owner !== app.space) return@setItems
                when {
                    n.deleted -> save(n,n.copy(deleted=false),true)
                    index==0 -> save(n,n.copy(pinned=!n.pinned))
                    index==1 -> move(n)
                    index==2 -> save(n,n.copy(deleted=true),true)
                    index==3 -> history(n.id)
                    index==4 -> export(n.id)
                    else -> beginSelection(n.id)
                }
            }.show()
        }
        val current=note
        if(current?.id == id) show(current)
        else app.io({ dao.get(id)?.let { Note.read(it.body) } }) { it?.let(::show) }
    }

    private fun move(n: Note) {
        val owner = app.space
        app.io({ dao.folders() }) { available ->
            folders = available
            val names = listOf("新建文件夹…", DEFAULT_FOLDER) + available
            panel = AlertDialog.Builder(this).setTitle("移到文件夹").setItems(names.toTypedArray()) { _, index ->
                if (owner !== app.space) return@setItems
                when (index) {
                    0 -> folderDialog(move = n)
                    1 -> save(n, n.copy(folder = ""))
                    else -> save(n, n.copy(folder = names[index]))
                }
            }.show()
        }
    }

    private fun renameFolder(name: String?) {
        if (name != null) { folderDialog(previous = name); return }
        val options = folders.toTypedArray()
        val owner = app.space
        panel = AlertDialog.Builder(this).setTitle("选择要重命名的文件夹").setItems(options) { _, index ->
            if (owner === app.space) folderDialog(previous = options[index])
        }.show()
    }

    private fun folderDialog(previous: String? = null, move: Note? = null) {
        prompt(if (previous == null) "新建文件夹" else "重命名文件夹", "文件夹名称",
            previous.orEmpty(), if (previous == null) "创建" else "保存") { name ->
            folderError(name, folders)?.let { return@prompt it }
            app.io({ dao.editFolder(previous, name) }) { error ->
                if (error != null) { toast(error); return@io }
                folders = (folders - listOfNotNull(previous).toSet()) + name
                if (move != null) {
                    save(move, move.copy(folder = name))
                } else {
                    if (previous == null || filter.folder == previous) select(LibraryFilter(folder = name, tasks = filter.tasks))
                    else refresh()
                    if (previous == null) page?.drawer(false)
                    app.trigger(true)
                }
            }
            null
        }
    }

    private fun prompt(title: String, hint: String, initial: String, action: String, accept: (String) -> String?) {
        val owner = app.space
        val field = EditText(this).apply {
            setSingleLine()
            this.hint = hint
            contentDescription = hint
            setText(initial)
            selectAll()
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            imeOptions = android.view.inputmethod.EditorInfo.IME_ACTION_DONE
        }
        val wrapper = column().apply { pad(20, 8); item(field, MATCH, 50) }
        val dialog = AlertDialog.Builder(this).setTitle(title).setView(wrapper)
            .setPositiveButton(action, null).setNegativeButton("取消", null).create()
        panel = dialog
        dialog.window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE)
        dialog.show()
        val commit = dialog.getButton(DialogInterface.BUTTON_POSITIVE)
        commit.setOnClickListener {
            if (owner !== app.space) { dialog.dismiss(); return@setOnClickListener }
            val problem = accept(field.text.toString().trim())
            if (problem == null) dialog.dismiss() else field.error = problem
        }
        field.setOnEditorActionListener { _, _, _ -> commit.performClick(); true }
        field.requestFocus()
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
        val currentTheme = themeMode()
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
                item(label(app.status,14f,accent), MATCH, 42)
                item(label(account.root,13f,dim).apply { pad(0,8) },MATCH)
                if (config.expired) item(label("会话已失效。离线内容已保留，重新登录后继续同步。",14f,accent),MATCH)
                else item(Switch(this@MainActivity).apply {
                    text="暂停同步"
                    isChecked=config.paused
                    setOnCheckedChangeListener { _,paused -> app.pause(paused) }
                },MATCH,54)
                item(label("切换或退出后，本账号的离线资料会保留在此设备，重新登录相同账号即可继续。",13f,dim),MATCH)
            }
            item(Space(this@MainActivity), MATCH, 16)
            item(label("外观主题", 13f, dim).apply { pad(0, 4) }, MATCH)
            item(row().apply {
                pad(0, 6)
                ThemeMode.entries.forEachIndexed { index, mode ->
                    if (index > 0) item(Space(this@MainActivity), 8)
                    item(chip(mode.label, mode == currentTheme) {
                        applyThemeChoice(mode)
                    }.apply {
                        one()
                        pad(6, 10)
                    }, 0, WRAP, 1f)
                }
            }, MATCH)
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

    private fun history(id: String) {
        val owner = app.space
        app.io({ dao.versions(id) }) { versions ->
            if (versions.isEmpty()) { toast("这篇备忘暂无历史版本"); return@io }
            val times = SimpleDateFormat("MM-dd HH:mm:ss", Locale.CHINA)
            val labels = versions.map { times.format(Date(it.savedAt)) + "  " + it.title.take(30) }
            panel = AlertDialog.Builder(this).setTitle("本机版本历史 · 最近 20 版")
                .setItems(labels.toTypedArray()) { _, index ->
                    if (owner === app.space) previewVersion(owner, id, versions[index].key)
                }.setNegativeButton("关闭", null).show()
        }
    }

    private fun previewVersion(owner: Workspace, id: String, key: Long) {
        app.io({ dao.version(id,key)?.let { Note.read(it.body) } }) { past ->
            if (past == null) { toast("该版本已过期"); return@io }
            val body = past.blocks.joinToString("\n") {
                when (it.type) {
                    "image" -> "［图片］"
                    "check" -> (if (it.checked) "☑ " else "☐ ") + it.plain
                    else -> it.plain
                }
            }
            panel = AlertDialog.Builder(this).setTitle("恢复前会备份当前正文")
                .setMessage(body).setNegativeButton("取消", null).setPositiveButton("恢复此版本") { _, _ ->
                    if (owner !== app.space) return@setPositiveButton
                    app.io({ dao.restore(id, key) }) { restored ->
                        if (restored == null) toast("版本不可用，请刷新后重试")
                        else {
                            if (note?.id == id) openEditor(restored,true) else refresh()
                            toast("已恢复，原正文保留在版本历史中")
                            app.trigger(true)
                        }
                    }
                }.show()
        }
    }

    private fun viewPicture(field: NoteEditor, id: String) {
        hideKeyboard()
        val owner = app.space
        app.io({ file(id).mime()?.let { it to sampledImage(file(id).path, 2560) } }) { result ->
            if (field !== editor || isDestroyed) return@io
            val bitmap = result?.second
            if (bitmap == null) { toast("图片尚未下载或已损坏"); return@io }
            viewer?.dismiss()
            viewer = pictureDialog(bitmap, copy = {
                if (owner === app.space) app.io({
                    runCatching { clipboardImage(file(id), result.first) }.getOrNull()
                }) { uri ->
                    if (uri == null || runCatching { copyPicture(uri) }.isFailure) toast("复制图片失败")
                    else toast("已复制图片")
                }
            }, export = {
                if (owner === app.space) saveAs(id, result.first, "Jotfinch-" + id.take(8) + "." + result.first.suffix())
            }).also { it.show() }
        }
    }

    private fun export(id: String?) {
        if (exporting || writingFile != null) return
        exporting = true
        toast(if (id == null) "正在打包全部备忘，不含最近删除" else "正在打包备忘与原图")
        app.io({ runCatching { makeArchive(cacheDir, id) } }) { archive ->
            exporting = false
            if (isDestroyed) { archive.getOrNull()?.delete(); return@io }
            archive.fold({ saveAs(it.name, "application/zip", "Jotfinch.zip") }, {
                toast(when (it) {
                    is MissingPicture -> "有原图未下载或损坏，未导出。请同步后重试"
                    is NoSuchElementException -> "没有可导出的备忘"
                    else -> "导出失败，请检查存储空间后重试"
                })
            })
        }
    }

    private fun saveAs(key: String, mime: String, suggested: String) {
        if (writingFile != null) return
        writingFile = key
        pickedFor = renderedScope
        try {
            startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = mime
                putExtra(Intent.EXTRA_TITLE, suggested)
            }, 45)
        } catch (_: ActivityNotFoundException) {
            if (key.endsWith(".zip")) java.io.File(cacheDir,key).delete()
            writingFile = null
            toast("找不到系统文件选择器")
        }
    }

    @Deprecated("Document picker")
    override fun onActivityResult(requestCode:Int,resultCode:Int,data:Intent?) {
        super.onActivityResult(requestCode,resultCode,data)
        if (pickedFor != app.space.id || requestCode !in 44..45) return
        pickedFor = null
        val uri = data?.data?.takeIf { resultCode == RESULT_OK && it.scheme == "content" }
        if (requestCode == 45) {
            val key = writingFile ?: return
            writingFile = null
            app.io({
                val temporary = key.endsWith(".zip")
                val source = if (temporary) java.io.File(cacheDir,key) else file(key)
                try {
                    if (uri != null) runCatching { writeDocument(source, uri) }.isSuccess else null
                } finally { if (temporary) source.delete() }
            }) { ok -> if (ok != null) toast(if (ok) "已保存文件" else "保存失败，请检查目标位置") }
            return
        }
        val field = editor ?: return
        if (uri == null) return
        app.io({ runCatching {
            stageImages(this@MainActivity,listOf(uri), false).single().also { dao.queue(it) }
        }.getOrNull() }) { media ->
            if (media == null) toast("请选择 10 MiB 内的 PNG、JPEG 或 WebP 图片")
            else if (field === editor) field.insertImage(media.id)
        }
    }
}

fun date(value:Long,full:Boolean=false):String = SimpleDateFormat(if(full) "M月d日  HH:mm"
    else if(DateUtils.isToday(value)) "HH:mm" else "M月d日",Locale.CHINA).format(Date(value))
