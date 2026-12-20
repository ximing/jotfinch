package plus.aimo.jotfinch

import android.content.Context
import android.graphics.Paint
import android.view.*
import android.widget.*

class NoteAdapter(
    private val ctx: Context,
    private val actions: (String) -> Unit,
    private val open: (Preview) -> Unit,
    private val check: (Preview) -> Unit
) : BaseAdapter() {
    private var items = listOf<Preview>()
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
            item(box, MATCH)
            item(Space(c), MATCH, 12)
        }
    }

    override fun getView(position: Int, convert: View?, parent: ViewGroup): View {
        val row = convert as? Row ?: Row(ctx)
        val n = getItem(position)
        val task = n.blockId != null
        row.marker.visibility = if (task) View.GONE else View.VISIBLE
        row.line.background = ctx.shape(folderColor(n.folder), 2)
        row.pin.visibility = if (n.pinned) View.VISIBLE else View.GONE
        row.check.visibility = if (task) View.VISIBLE else View.GONE
        row.emptyCheck.visibility = if (n.checked) View.GONE else View.VISIBLE
        row.fullCheck.visibility = if (n.checked) View.VISIBLE else View.GONE
        row.check.contentDescription = if (n.checked) "标为未完成" else "标为已完成"
        row.check.setOnClickListener { if (task) check(n) }
        row.checklist.visibility = if (!task && n.hasChecks) View.VISIBLE else View.GONE
        row.title.text = n.title
        row.title.paintFlags = if (n.checked) row.title.paintFlags or Paint.STRIKE_THRU_TEXT_FLAG
            else row.title.paintFlags and Paint.STRIKE_THRU_TEXT_FLAG.inv()
        row.title.setTextColor(if (n.checked) ctx.dim else ctx.ink)
        row.summary.setTextColor(if (n.blocked) ctx.accent else ctx.dim)
        row.summary.text = when {
            n.blocked -> "仅存本机，内容超限或不支持，修改后重试"
            task && n.preview == n.title -> n.folder.ifEmpty { DEFAULT_FOLDER }
            else -> n.preview.ifBlank { n.title }
        }
        row.date.text = date(n.updatedAt)
        row.box.setOnClickListener { open(n) }
        row.box.setOnLongClickListener { actions(n.id); true }
        return row
    }
}
