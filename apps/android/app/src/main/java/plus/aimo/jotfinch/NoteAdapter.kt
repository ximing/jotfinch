package plus.aimo.jotfinch

import android.content.Context
import android.graphics.Paint
import android.text.SpannableString
import android.text.Spanned
import android.text.style.BackgroundColorSpan
import android.view.*
import android.widget.*

class NoteAdapter(
    private val ctx: Context,
    private val actions: (String) -> Unit,
    private val open: (Preview) -> Unit,
    private val check: (Preview) -> Unit
) : BaseAdapter() {
    private var items = listOf<Preview>()
    var filter = LibraryFilter()
    var selection: Set<String>? = null
    var select: (String) -> Unit = {}
    var swipe: (String, Boolean) -> Unit = { _, _ -> }

    private fun tagged(text: String): CharSequence {
        val term = filter.query.trim()
        if (term.isBlank()) return text
        return SpannableString(text).apply {
            var from = text.indexOf(term, ignoreCase = true)
            while (from >= 0) {
                setSpan(BackgroundColorSpan(if (ctx.dark) 0xff685515.toInt() else 0xffffe484.toInt()),
                    from, from + term.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                from = text.indexOf(term, from + term.length, true)
            }
        }
    }
    fun show(data: List<Preview>) {
        items = data
        notifyDataSetChanged()
    }
    override fun getCount() = items.size
    override fun getItem(position: Int) = items[position]
    override fun getItemId(position: Int) = (items[position].blockId ?: items[position].id).hashCode().toLong()

    private class Row(c: Context) : LinearLayout(c) {
        val title = c.label("", 17f, c.ink, true).one()
        val summary = c.label("", 14f, c.dim).one()
        val date = c.label("", 14f, c.dim).one()
        val box = c.row()
        val swipe = CardSwipe(c, box)
        val line = View(c)
        val pin = GlyphView(c, Glyph.PIN, c.dim, 16)
        val checklist = GlyphView(c, Glyph.CHECK, c.dim, 16)
        val emptyCheck = GlyphView(c, Glyph.CIRCLE, c.dim, 25)
        val fullCheck = GlyphView(c, Glyph.CHECK, c.accent, 25)
        val check = FrameLayout(c)
        val marker = c.row()
        init {
            orientation = VERTICAL
            box.background = c.tap(c.card, 17)
            box.minimumHeight = c.dp(72)
            box.setPadding(0, c.dp(12), c.dp(13), c.dp(12))
            marker.gravity = Gravity.TOP
            marker.setPadding(c.dp(16), c.dp(5), c.dp(8), 0)
            marker.item(line, 3, 14)
            box.item(marker, WRAP, MATCH)
            check.addView(emptyCheck)
            check.addView(fullCheck)
            check.background = c.tap(radius = 24)
            box.item(check, 48, 48)
            box.item(c.column().apply {
                item(c.row().apply {
                    item(title, 0, WRAP, 1f)
                    item(pin, 22, 22)
                }, MATCH)
                item(Space(c), MATCH, 3)
                item(c.row().apply {
                    item(date)
                    item(Space(c), 6)
                    item(checklist, 18, 18)
                    item(summary, 0, WRAP, 1f)
                }, MATCH)
            }, 0, WRAP, 1f)
            item(swipe, MATCH)
            item(Space(c), MATCH, 12)
        }
    }

    override fun getView(position: Int, convert: View?, parent: ViewGroup): View {
        val row = convert as? Row ?: Row(ctx)
        val n = getItem(position)
        val task = n.blockId != null
        val choosing = selection != null
        val selected = selection?.contains(n.id) ?: n.checked
        row.swipe.bind(n.pinned)
        row.swipe.swipe = if (filter.trash || task || choosing) null else { pin -> swipe(n.id, pin) }
        row.box.background = ctx.tap(if (choosing && selected) ctx.honey else ctx.card, 17)
        row.marker.visibility = if (task || choosing) View.GONE else View.VISIBLE
        row.line.background = ctx.shape(folderColor(n.folder), 2)
        row.pin.visibility = if (n.pinned) View.VISIBLE else View.GONE
        row.check.visibility = if (task || choosing) View.VISIBLE else View.GONE
        row.emptyCheck.visibility = if (selected) View.GONE else View.VISIBLE
        row.fullCheck.visibility = if (selected) View.VISIBLE else View.GONE
        row.check.contentDescription = if (choosing) (if (selected) "取消选择" else "选择备忘")
            else if (n.checked) "标为未完成" else "标为已完成"
        row.check.setOnClickListener { if (choosing) select(n.id) else if (task) check(n) }
        row.checklist.visibility = if (!task && n.hasChecks) View.VISIBLE else View.GONE
        row.title.text = tagged(n.title)
        row.title.paintFlags = if (n.checked) row.title.paintFlags or Paint.STRIKE_THRU_TEXT_FLAG
            else row.title.paintFlags and Paint.STRIKE_THRU_TEXT_FLAG.inv()
        row.title.setTextColor(if (n.checked) ctx.dim else ctx.ink)
        row.summary.setTextColor(if (n.blocked) ctx.accent else ctx.dim)
        row.summary.text = tagged(when {
            n.blocked -> "仅存本机，内容超限或不支持，修改后重试"
            task && n.preview == n.title -> n.folder.ifEmpty { DEFAULT_FOLDER }
            else -> n.preview.ifBlank { n.title }
        })
        row.date.text = date(n.updatedAt)
        row.box.setOnClickListener { if (choosing) select(n.id) else open(n) }
        row.box.setOnLongClickListener { if (choosing) select(n.id) else actions(n.id); true }
        return row
    }
}
