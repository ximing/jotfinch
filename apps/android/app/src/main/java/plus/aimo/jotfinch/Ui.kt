package plus.aimo.jotfinch

import android.content.Context
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.*
import android.graphics.drawable.*
import android.text.TextUtils
import android.view.*
import android.widget.*
import androidx.core.graphics.PathParser

val Context.dark get() = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
val Context.ink get() = Color.parseColor(if (dark) "#F3F4F6" else "#1B1C1F")
val Context.dim get() = Color.parseColor(if (dark) "#B1B3B8" else "#626469")
val Context.muted get() = Color.parseColor(if (dark) "#303238" else "#E7E9EC")
val Context.card get() = Color.parseColor(if (dark) "#222327" else "#FFFFFF")
val Context.honey get() = Color.parseColor(if (dark) "#3B3219" else "#F0EEDC")
val Context.accent get() = getColor(if (dark) R.color.amber_dark else R.color.amber_light)
val Context.paper get() = getColor(if (dark) R.color.paper_dark else R.color.paper_light)
fun Context.dp(value:Int): Int = (resources.displayMetrics.density * value + .5f).toInt()
fun Context.shape(color: Int, radius: Int = 14) = GradientDrawable().also {
    it.cornerRadius = dp(radius).toFloat()
    it.setColor(color)
}
fun Context.tap(color: Int = Color.TRANSPARENT, radius: Int = 14) =
    RippleDrawable(ColorStateList.valueOf(0x34e6ab31),shape(color,radius),shape(Color.WHITE,radius))

const val MATCH = ViewGroup.LayoutParams.MATCH_PARENT
const val WRAP = ViewGroup.LayoutParams.WRAP_CONTENT
fun View.pad(h:Int,v:Int=0) = setPadding(context.dp(h),context.dp(v),context.dp(h),context.dp(v))
fun Context.row() = LinearLayout(this).apply { orientation=LinearLayout.HORIZONTAL; gravity=Gravity.CENTER_VERTICAL }
fun Context.column() = LinearLayout(this).apply { orientation=LinearLayout.VERTICAL }
fun LinearLayout.item(view:View,w:Int=WRAP,h:Int=WRAP,weight:Float=0f) {
    addView(view,LinearLayout.LayoutParams(if(w>0) context.dp(w) else w,if(h>0) context.dp(h) else h,weight))
}
fun Context.label(value:String,size:Float=15f,tint:Int=ink,strong:Boolean=false)=TextView(this).apply {
    text=value
    textSize=size
    setTextColor(tint)
    gravity=Gravity.CENTER_VERTICAL
    if (strong) setTypeface(typeface,Typeface.BOLD)
}
fun TextView.one() = apply { maxLines=1;ellipsize=TextUtils.TruncateAt.END }
fun Context.chip(value:String,on:Boolean=false,action:()->Unit)=label(value,14f,
    if (on) accent else ink,on).apply {
    background=tap(if(on) honey else muted,24)
    gravity=Gravity.CENTER
    pad(16,8)
    setOnClickListener { action() }
}

enum class Glyph(val path:String) {
    DRAWER("M2.5 5H21.5M2.5 12H14M2.5 19H21.5M18 10L21 12L18 14Z"),
    CLOSE_DRAWER("M2.5 5H21.5M2.5 12H14M2.5 19H21.5M21 10L18 12L21 14Z"),
    GRID("M6 6H6.1M18 6H18.1M6 18H6.1M18 18H18.1"),
    ADD("M3 12H21M12 3V21"),
    CLEAR("M5 5L19 19M5 19L19 5"),
    NOTES("M6 2H18Q20 2 20 4V20Q20 22 18 22H6Q4 22 4 20V4Q4 2 6 2ZM8 7H16M8 12H16M8 17H13"),
    BIN("M3 6H21M9 6C9 1 15 1 15 6M5 8L6 20Q6 22 8 22H16Q18 22 18 20L19 8M10 10V17M14 10V17"),
    CIRCLE("M21 12A9 9 0 1 1 3 12A9 9 0 1 1 21 12"),
    BACK("M15 4L7 12L15 20"),
    SEARCH("M17 10A7 7 0 1 1 3 10A7 7 0 1 1 17 10M15 15L21 21"),
    MORE("M5 12H5.2M12 12H12.2M19 12H19.2"),
    PIN("M8 3H16M9 4L8 11L5 14V15H19V14L16 11L15 4M12 16V22"),
    CHECK("M21 12A9 9 0 1 1 3 12A9 9 0 1 1 21 12M8 12L11 15L16 9"),
    LIST("M4 6H5M4 12H5M4 18H5M10 6H21M10 12H21M10 18H21"),
    PHOTO("M5 4H19Q21 4 21 6V18Q21 20 19 20H5Q3 20 3 18V6Q3 4 5 4ZM3 17L9 11L15 17M13 15L17 11L21 15M17 8A1 1 0 1 1 15 8A1 1 0 1 1 17 8"),
    UNDO("M8 5L3 10L8 15M3 10H15C22 10 22 19 16 19H12"),
    REDO("M16 5L21 10L16 15M21 10H9C2 10 2 19 8 19H12"),
    FOLDER("M5 4H8L11 8H20Q22 8 22 11V18Q22 20 20 20H4Q2 20 2 18V7Q2 4 5 4ZM9 5H16Q19 5 19.5 8"),
    CLOUD("M6 19C0 19 0 10 6 10C7 2 18 2 18 10C24 10 24 19 18 19ZM9 13L11 15L15 11"),
    DONE("M4 12L10 18L20 6")
}
class GlyphView(context:Context, glyph:Glyph, tint:Int, val scaleDp:Int): View(context) {
    private val path = PathParser.createPathFromPathData(glyph.path)
    private val brush=Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style=Paint.Style.STROKE
        strokeWidth=if(glyph==Glyph.MORE || glyph==Glyph.GRID) 3.6f else 1.65f
        strokeCap=Paint.Cap.ROUND
        strokeJoin=Paint.Join.ROUND
        color=tint
    }
    fun tint(color: Int) {
        brush.color = color
        invalidate()
    }
    override fun onDraw(canvas:Canvas) {
        val size=context.dp(scaleDp)
        canvas.translate((width-size)/2f,(height-size)/2f)
        canvas.scale(size/24f,size/24f)
        canvas.drawPath(path,brush)
    }
}

fun Context.icon(glyph:Glyph,description:String,tint:Int=ink,size:Int=23,action:(View)->Unit)=
    GlyphView(this,glyph,tint,size).apply {
        background=tap()
        contentDescription=description
        tooltipText=description
        setOnClickListener(action)
    }
