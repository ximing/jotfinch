package plus.aimo.jotfinch

import android.content.Context
import android.graphics.Color
import android.view.*
import android.widget.*

class NoteAdapter(private val ctx:Context, private val actions:(String)->Unit, private val open:(String)->Unit):BaseAdapter() {
    private var items = listOf<Preview>()
    fun show(data:List<Preview>) {
        items=data
        notifyDataSetChanged()
    }
    override fun getCount()=items.size
    override fun getItem(position:Int)=items[position]
    override fun getItemId(position:Int)=items[position].id.hashCode().toLong()

    private class Row(c:Context):LinearLayout(c) {
        val section=c.label("",14f,c.dim,true)
        val title=c.label("",18f,c.ink,true).one()
        val subtitle=c.label("",14f,c.dim).one()
        val date=c.label("",13f,c.dim)
        val box=c.column()
        val pin=GlyphView(c,Glyph.PIN,c.accent,16)
        init {
            orientation=VERTICAL
            section.pad(4,7)
            item(section,MATCH)
            box.pad(16,13)
            box.background=c.tap(c.card,17)
            box.item(c.row().apply {
                item(title,0,WRAP,1f)
                item(pin,26,24)
                item(date)
            },MATCH)
            box.item(Space(c),MATCH,6)
            box.item(subtitle,MATCH)
            item(box,MATCH)
            item(Space(c),MATCH,9)
        }
    }
    override fun getView(position:Int,convert:View?,parent:ViewGroup):View {
        val row=convert as? Row ?: Row(ctx)
        val n=getItem(position)
        row.section.visibility=if (position==0 || n.pinned!=getItem(position-1).pinned) View.VISIBLE else View.GONE
        row.section.text=if(n.pinned) "置顶" else "最近编辑"
        row.pin.visibility=if(n.pinned) View.VISIBLE else View.GONE
        row.title.text=n.title
        row.subtitle.setTextColor(if(n.blocked) ctx.accent else ctx.dim)
        row.subtitle.text=if(n.blocked) "仅存本机，内容超限或不支持，修改后重试" else listOf(n.folder,n.preview).filter { it.isNotEmpty() }.joinToString("   ·   ").ifBlank { "暂无正文" }
        row.date.text=date(n.updatedAt)
        row.box.setOnClickListener { open(n.id) }
        row.box.setOnLongClickListener { actions(n.id);true }
        return row
    }
}
