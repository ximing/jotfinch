package plus.aimo.jotfinch

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.drawable.RippleDrawable
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.*

private fun View.glass(radius: Int = 24) {
    val c = context
    val fill = c.shape(if (c.dark) 0xff26272b.toInt() else 0xfff7f8fa.toInt(), radius)
    fill.setStroke(c.dp(1), if (c.dark) 0x28ffffff else Color.WHITE)
    background = RippleDrawable(ColorStateList.valueOf(0x28e8b807), fill, c.shape(Color.WHITE, radius))
    elevation = c.dp(5).toFloat()
    if (android.os.Build.VERSION.SDK_INT >= 28) {
        outlineAmbientShadowColor = 0x443d4756
        outlineSpotShadowColor = 0x333d4756
    }
}

/** A single home view keeps keyboard focus, search text, scroll position and drawer gestures independent. */
class LibraryPage(
    private val c: Context,
    private val adapter: NoteAdapter,
    initial: LibraryFilter,
    private val select: (LibraryFilter) -> Unit,
    private val more: (View) -> Unit,
    private val compose: () -> Unit,
    private val createFolder: () -> Unit,
    private val editFolder: (String?) -> Unit,
    private val hideKeyboard: () -> Unit
) : SlidingPanel(c) {
    private var filter = initial
    private val title = c.label("", 30f, c.ink, true).one()
    private val count = c.label("", 14f, c.dim).one()
    private val empty = c.label("", 16f, c.dim)
    private val notes = c.label("备忘", 15f)
    private val tasks = c.label("待办", 15f)
    private val choices = c.column()
    private val search = EditText(c)
    private val clear = c.icon(Glyph.CLEAR, "清空搜索", c.dim, 17) { search.text.clear() }
    private val add = c.icon(Glyph.ADD, "新建备忘录", Color.WHITE, 25) { compose() }
    private val cancel = c.chip("取消") { endSelection() }
    private val move = c.chip("移动", true) { moveSelection() }
    private val batch = c.row().apply {
        pad(14, 8)
        setBackgroundColor(c.paper)
        item(cancel, 0, 46, 1f)
        item(Space(c), 10)
        item(move, 0, 46, 1f)
        visibility = GONE
    }
    var endSelection: () -> Unit = {}
    var moveSelection: () -> Unit = {}
    fun selection(count: Int?) {
        batch.visibility = if (count == null) GONE else VISIBLE
        move.text = "移动 (" + (count ?: 0) + ")"
        move.isEnabled = count != null && count > 0
        add.visibility = if (filter.trash || count != null) GONE else VISIBLE
        overflow.isEnabled = count == null
        adapter.notifyDataSetChanged()
    }

    private val overflow = c.icon(Glyph.GRID, "更多选项", c.ink, 23, more)
    val list = ListView(c)
    private var suppress = false
    private val compact = resources.configuration.screenHeightDp < 500
    private val extra = ((resources.configuration.fontScale - 1.35f).coerceIn(0f, 1f) * 24f).toInt()
    private var drawerData: Library? = null
    private var drawerFilter: LibraryFilter? = null
    private var latest: Library? = null

    init {
        val bar = c.row().apply {
            clipToPadding = false
            clipChildren = false
            pad(16, 5)
            item(c.icon(Glyph.DRAWER, "打开侧栏") { drawer(true) }.apply {
                glass()
                toggle = this
            }, 42, 42)
            item(Space(c), 0, 1, 1f)
            item(c.row().apply {
                glass()
                pad(4, 4)
                for (tab in listOf(notes, tasks)) {
                    tab.gravity = Gravity.CENTER
                    tab.setOnClickListener {
                        val next = tab === tasks
                        if (next == filter.tasks) return@setOnClickListener
                        select(if (filter.trash) LibraryFilter(tasks = next)
                            else filter.copy(tasks = next, query = ""))
                    }
                    item(tab, 0, MATCH, 1f)
                }
            }, 138 + extra, 42 + extra)
            item(Space(c), 0, 1, 1f)
            item(overflow.apply { glass() }, 42, 42)
        }
        search.apply {
            inputType = InputType.TYPE_CLASS_TEXT
            imeOptions = EditorInfo.IME_ACTION_SEARCH
            setSingleLine()
            setTextColor(c.ink)
            setHintTextColor(c.dim)
            setBackgroundColor(Color.TRANSPARENT)
            textSize = 16f
            pad(7)
            hint = "搜索"
            contentDescription = "搜索"
            importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO
            setText(initial.query)
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence, start: Int, before: Int, count: Int) {
                    clear.visibility = if (s.isEmpty()) GONE else VISIBLE
                    if (!suppress) select(filter.copy(query = s.toString()))
                }
                override fun afterTextChanged(s: Editable) {}
            })
            setOnEditorActionListener { _, _, _ -> hideKeyboard(); true }
        }
        val lookup = c.row().apply {
            glass()
            setPadding(c.dp(12), 0, c.dp(5), 0)
            item(GlyphView(c, Glyph.SEARCH, c.dim, 17), 18, MATCH)
            item(search, 0, MATCH, 1f)
            item(clear, 34, MATCH)
        }
        val body = c.column().apply {
            clipChildren = false
            isFocusableInTouchMode = true
            item(bar, MATCH)
            item((if (compact) c.row() else c.column()).apply {
                pad(16)
                item(Space(c), 1, if (compact) 0 else 7)
                if (compact) item(title, 0, WRAP, 1f) else item(title, MATCH)
                item(count)
            }, MATCH)
            item(c.column().apply {
                clipToPadding = false
                clipChildren = false
                setPadding(c.dp(16), c.dp(if (compact) 4 else 10), c.dp(16), c.dp(12))
                item(lookup, MATCH, 41 + extra)
            }, MATCH)
        }
        list.apply {
            divider = null
            isVerticalScrollBarEnabled = false
            setPadding(c.dp(16), 0, c.dp(16), c.dp(100))
            clipToPadding = false
            adapter = this@LibraryPage.adapter
            setSelector(android.R.color.transparent)
            setOnScrollListener(object : AbsListView.OnScrollListener {
                override fun onScrollStateChanged(view: AbsListView, state: Int) {
                    if (state == AbsListView.OnScrollListener.SCROLL_STATE_TOUCH_SCROLL && search.hasFocus()) {
                        search.clearFocus()
                        hideKeyboard()
                    }
                }
                override fun onScroll(view: AbsListView, first: Int, visible: Int, total: Int) {}
            })
        }
        empty.gravity = Gravity.CENTER
        empty.setLineSpacing(c.dp(7).toFloat(), 1f)
        empty.setPadding(0,0,0,c.dp(76))
        body.item(FrameLayout(c).apply {
            addView(empty)
            addView(list)
            list.emptyView = empty
        }, MATCH, 0, 1f)
        content.addView(body)
        add.apply {
            background = c.tap(HIGHLIGHT, 30)
            elevation = c.dp(6).toFloat()
            if (android.os.Build.VERSION.SDK_INT >= 28) {
                outlineAmbientShadowColor = 0x55756837
                outlineSpotShadowColor = 0x55756837
            }
        }
        content.addView(add, LayoutParams(c.dp(56), c.dp(56), Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL).apply {
            bottomMargin = c.dp(if (compact) 10 else 27)
        })
        content.addView(batch, LayoutParams(MATCH, WRAP, Gravity.BOTTOM))
        panel.apply {
            clipToPadding = false
            clipChildren = false
            pad(16)
            item(c.row().apply {
                clipToPadding = false
                clipChildren = false
                pad(0, 5)
                item(c.icon(Glyph.CLOSE_DRAWER, "收起侧栏") { drawer(false) }.apply { glass() }, 42, 42)
            }, MATCH)
            choices.setPadding(0, c.dp(10), 0, c.dp(8))
            item(ScrollView(c).apply {
                isVerticalScrollBarEnabled = false
                addView(choices)
            }, MATCH, 0, 1f)
            item(c.label("新建文件夹", 17f, HIGHLIGHT, true).apply {
                pad(8)
                contentDescription = "新建文件夹"
                background = c.tap()
                setOnClickListener { createFolder() }
            }, MATCH, 54 + extra)
        }
        onOpening = {
            search.clearFocus()
            hideKeyboard()
            latest?.let(::fillDrawer)
        }
        update(initial)
    }

    fun focusSearch() {
        search.requestFocus()
        c.getSystemService(android.view.inputmethod.InputMethodManager::class.java).showSoftInput(search, 0)
    }

    fun update(value: LibraryFilter) {
        filter = value
        adapter.filter = value
        title.text = value.title
        if (search.text.toString() != value.query) {
            suppress = true
            search.setText(value.query)
            suppress = false
        }
        clear.visibility = if (value.query.isEmpty()) GONE else VISIBLE
        add.visibility = if (value.trash || adapter.selection != null) GONE else VISIBLE
        add.contentDescription = if (value.tasks) "新建待办" else "新建备忘录"
        add.tooltipText = add.contentDescription
        for (tab in listOf(notes, tasks)) {
            val active = (tab === tasks) == value.tasks
            tab.isSelected = active
            tab.setTextColor(if (active) HIGHLIGHT else c.dim)
            tab.setTypeface(tab.typeface, if (active) android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL)
            tab.background = c.tap(if (active) c.muted else Color.TRANSPARENT, 20)
        }
    }

    fun show(data: Library) {
        count.text = if (filter.tasks) {
            val remaining = data.rows.count { !it.checked }
            "共 " + data.rows.size + " 条待办 · " + remaining + " 条未完成"
        } else data.rows.size.toString() + " 条备忘"
        empty.text = when {
            filter.query.isNotBlank() -> "没有找到匹配的内容"
            filter.trash -> "最近删除为空"
            filter.tasks -> "暂无待办\n点下方 ＋ 添加一件事"
            filter.pinned -> "尚无置顶备忘"
            else -> "从一条备忘开始\n点下方 ＋ 记下想法"
        }
        adapter.show(data.rows)
        latest = data
        if (drawerOpen) fillDrawer(data)
    }

    private fun fillDrawer(data: Library) {
        val before = drawerData
        if (before != null && before.pinned == data.pinned && before.deleted == data.deleted &&
            before.folders == data.folders && drawerFilter?.folder == filter.folder &&
            drawerFilter?.section == filter.section) return
        drawerData = data.copy(rows = emptyList())
        drawerFilter = filter
        choices.removeAllViews()
        fun entry(label: String, number: Int, glyph: Glyph, key: Section, name: String? = null) {
            val selected = key == filter.section && name == filter.folder
            val tint = if (name == null) c.dim else folderColor(name)
            choices.item(c.row().apply {
                isSelected = selected
                pad(8)
                background = c.tap(if (selected) c.honey else Color.TRANSPARENT, 17)
                item(GlyphView(c, glyph, tint, 24), 24, 28)
                item(Space(c), if (name == null) 15 else 9)
                item(c.label(label, 16f, c.ink, true).one(), 0, WRAP, 1f)
                item(c.label(number.toString(), 14f, c.dim).apply { pad(3) })
                contentDescription = label + "，" + number
                setOnClickListener {
                    val tasks = filter.tasks && key != Section.TRASH
                    select(LibraryFilter(key, name, tasks))
                    drawer(false)
                }
                if (!name.isNullOrEmpty()) setOnLongClickListener { editFolder(name); true }
            }, MATCH, 48 + extra)
        }
        entry(Section.ALL.label, data.total, Glyph.NOTES, Section.ALL)
        entry(Section.PINNED.label, data.pinned, Glyph.PIN, Section.PINNED)
        entry(Section.TRASH.label, data.deleted, Glyph.BIN, Section.TRASH)
        choices.item(Space(c), MATCH, 12)
        choices.item(c.row().apply {
            pad(9)
            item(c.label("文件夹", 14f, c.dim), 0, MATCH, 1f)
            if (data.folders.size > 1) item(c.label("编辑", 15f, HIGHLIGHT, true).apply {
                gravity = Gravity.END or Gravity.CENTER_VERTICAL
                background = c.tap()
                contentDescription = "编辑文件夹"
                setOnClickListener { editFolder(null) }
            }, 50, MATCH)
        }, MATCH, 42 + extra)
        data.folders.forEach { (name, total) ->
            entry(name.ifEmpty { DEFAULT_FOLDER }, total, Glyph.FOLDER, Section.ALL, name)
        }
    }
}
