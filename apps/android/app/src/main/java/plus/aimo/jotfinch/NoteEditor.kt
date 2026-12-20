package plus.aimo.jotfinch

import android.content.Context
import android.graphics.*
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.ColorDrawable
import android.text.*
import android.text.style.*
import android.util.LruCache
import android.view.*
import android.view.inputmethod.BaseInputConnection
import android.widget.EditText

private class Ink(val multiplier: Float, val bold: Boolean, val strike: Boolean) : MetricAffectingSpan() {
    override fun updateMeasureState(p: TextPaint) {
        p.textSize *= multiplier
        p.isFakeBoldText = bold
    }
    override fun updateDrawState(p: TextPaint) {
        updateMeasureState(p)
        p.isStrikeThruText = strike
        if (strike) p.alpha = 123
    }
}
private class SearchHit(color: Int) : BackgroundColorSpan(color)
private class Indent(padding: Int) : LeadingMarginSpan.Standard(padding)
private data class Snapshot(val blocks: List<Block>, val offset: Int)

fun sampledImage(path: String, limit: Int): Bitmap? {
    val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(path, o)
    if (o.outWidth < 1 || o.outHeight < 1) return null
    o.inJustDecodeBounds = false
    o.inSampleSize = 1
    while (maxOf(o.outWidth, o.outHeight) / o.inSampleSize > limit) o.inSampleSize *= 2
    val source = BitmapFactory.decodeFile(path, o) ?: return null
    val direction = runCatching {
        android.media.ExifInterface(path).getAttributeInt(android.media.ExifInterface.TAG_ORIENTATION, 1)
    }.getOrDefault(1)
    if (direction !in 2..8) return source
    val matrix = Matrix().apply {
        when (direction) {
            2 -> setScale(-1f, 1f)
            3 -> setRotate(180f)
            4 -> setScale(1f, -1f)
            5 -> { setRotate(90f); postScale(-1f, 1f) }
            6 -> setRotate(90f)
            7 -> { setRotate(-90f); postScale(-1f, 1f) }
            8 -> setRotate(-90f)
        }
    }
    return Bitmap.createBitmap(source, 0, 0, source.width, source.height, matrix, true).also {
        if (it !== source) source.recycle()
    }
}

/** Keep one native input connection. Never replace its Editable while composing Chinese text. */
class NoteEditor(context: Context, private val app: FinchApp) : EditText(context) {
    private val density = resources.displayMetrics.density
    private fun dp(n: Int) = (density * n).toInt()
    private val amber = context.getColor(R.color.amber)
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG)
    private val tick = Path()
    private val cache = LruCache<String,Bitmap>(5)
    private val loading = mutableSetOf<String>()
    private var drawing = false
    private var needle = ""
    fun highlight(term: String, blockId: String?) {
        needle = term.trim()
        if (needle.isEmpty()) return
        val row = blocks.indexOfFirst { it.id == blockId }
        val from = if (row < 0) 0 else blocks.start(row)
        val index = text.toString().indexOf(needle, from, true)
        if (index >= 0) setSelection(index)
        render()
        post { if (isAttachedToWindow) bringPointIntoView(selectionStart) }
    }
    private var typing: Run? = null
    private var typingAt = -1
    private val history = ArrayDeque<Snapshot>()
    private val future = ArrayDeque<Snapshot>()
    private var previousChange = 0L
    var blocks = listOf(Block(type = "title"))
        private set
    var changed: (List<Block>) -> Unit = {}
    var imageClick: (String) -> Unit = {}
    val composing get() = BaseInputConnection.getComposingSpanStart(text) != -1

    init {
        setBackgroundColor(Color.TRANSPARENT)
        setTextColor(context.ink)
        setHintTextColor(context.dim)
        setPadding(dp(22), dp(8), dp(22), dp(56))
        setLineSpacing(dp(7).toFloat(), 1.07f)
        gravity = Gravity.TOP or Gravity.START
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or
            InputType.TYPE_TEXT_FLAG_MULTI_LINE
        textSize = 18f
        hint = "写下想法…"
        contentDescription = "笔记正文"
        isSaveEnabled = false
        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence, start: Int, before: Int, count: Int) {
                if (drawing) return
                val input = s.subSequence(start, start + count).toString()
                val now = android.os.SystemClock.uptimeMillis()
                if (now - previousChange > 550 || input.contains('\n') || history.isEmpty()) remember(start)
                previousChange = now
                val style = typing?.takeIf { typingAt == start } ?: blocks.styleAt(start)
                blocks = blocks.replace(start, before, input, style)
                if (typingAt == start && !input.contains('\n')) typingAt += count
                else typing = null
            }
            override fun afterTextChanged(s: Editable) {
                if (drawing) return
                val model = blocks.flat()
                if (model != s.toString() && !composing) {
                    val pos = selectionStart.coerceIn(0, model.length)
                    drawing = true
                    s.replace(0, s.length, model)
                    setSelection(pos)
                    drawing = false
                }
                render()
                changed(blocks)
            }
        })
    }

    private fun remember(offset: Int = selectionStart) {
        history.addLast(Snapshot(blocks, offset))
        if (history.size > 60) history.removeFirst()
        future.clear()
        previousChange = 0
    }

    fun load(data: List<Block>, position: Int = selectionStart) {
        drawing = true
        blocks = data
        typing = null
        val value = blocks.flat()
        if (value != text.toString()) {
            setText(value)
            setSelection(position.coerceIn(0, value.length))
        }
        render()
        drawing = false
    }

    private fun apply(data: List<Block>, pos: Int = selectionStart) {
        if (data == blocks) return
        val end = selectionEnd
        remember()
        load(data, pos)
        setSelection(pos.coerceIn(0, length()), end.coerceIn(pos.coerceIn(0, length()), length()))
        changed(blocks)
    }

    fun undo(redo: Boolean = false) {
        val src = if (redo) future else history
        val dst = if (redo) history else future
        val snap = src.removeLastOrNull() ?: return
        dst.addLast(Snapshot(blocks, selectionStart))
        previousChange = 0
        load(snap.blocks, snap.offset)
        setSelection(snap.offset.coerceIn(0, length()))
        changed(blocks)
    }

    private fun row() = blocks.point(selectionStart).row
    fun activeKind() = blocks[row()].type
    fun activeStyle() = typing?.takeIf { typingAt == selectionStart }
        ?: blocks.styleAt(if (selectionStart == selectionEnd) selectionStart else minOf(selectionStart, selectionEnd) + 1)

    fun format(change: (Run) -> Run) {
        val l = minOf(selectionStart,selectionEnd)
        val r = maxOf(selectionStart,selectionEnd)
        if (l == r) {
            typing = change(activeStyle())
            typingAt = l
        } else apply(blocks.format(l, r, change))
    }
    fun kind(type: String) {
        val first = blocks.point(minOf(selectionStart, selectionEnd)).row
        val last = blocks.point(maxOf(selectionStart, selectionEnd - 1)).row
        val turnOff = (first..last).all { blocks[it].type == type }
        apply(blocks.mapIndexed { i, b ->
            if (i !in first..last || b.type == "image") b
            else b.copy(type = if (turnOff) "text" else type, checked = false)
        })
    }
    fun toggle(index: Int = row()) {
        if (blocks[index].type != "check") return
        apply(blocks.mapIndexed { i, b -> if (i == index) b.copy(checked = !b.checked) else b })
    }
    fun insertImage(id: String) {
        val at = row()
        val prefix = blocks.take(at + if (blocks[at].plain.isEmpty()) 0 else 1)
        val result = prefix + Block(type = "image", attachmentId = id) + Block() + blocks.drop(at + 1)
        apply(result, result.start(prefix.size + 1))
    }

    fun render() {
        val e = text ?: return
        if (e.length != blocks.sumOf { it.plain.length + 1 } - 1) return
        e.getSpans(0, e.length, Any::class.java).forEach {
            if (it is Ink || it is Indent || it is ImageSpan || it is SearchHit) e.removeSpan(it)
        }
        var offset = 0
        for (block in blocks) {
            val end = offset + block.plain.length
            val paragraphEnd = minOf(e.length, end + 1)
            if (block.type in listOf("check","bullet","ordered"))
                e.setSpan(Indent(dp(33)), offset, paragraphEnd, Spanned.SPAN_INCLUSIVE_EXCLUSIVE)
            val scale = when (block.type) { "title" -> 1.56f; "heading" -> 1.2f; else -> 1f }
            if (block.type == "image") {
                val id = requireNotNull(block.attachmentId)
                val bitmap = cache.get(id)
                val maxWidth = (width - paddingLeft - paddingRight).coerceAtLeast(dp(90))
                val icon = if (bitmap != null) {
                    val scaleTo = minOf(maxWidth.toFloat()/bitmap.width, dp(240).toFloat()/bitmap.height)
                    BitmapDrawable(resources,bitmap).apply {
                        setBounds(0,0,(scaleTo * bitmap.width).toInt(),(scaleTo * bitmap.height).toInt())
                    }
                } else {
                    if (loading.add(id)) app.io({ sampledImage(file(id).path, 768) }) { decoded ->
                        if (decoded != null) {
                            cache.put(id, decoded)
                            render()
                        }
                    }
                    ColorDrawable(context.muted).apply { setBounds(0,0,maxWidth,dp(90)) }
                }
                e.setSpan(ImageSpan(icon),offset,end,Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            } else {
                for (run in block.runs) {
                    val size = when(run.size) { "s" -> 0.83f; "l" -> 1.22f; else -> 1f }
                    if (run.text.isNotEmpty()) e.setSpan(
                        Ink(size * scale, run.bold || scale > 1f, block.type == "check" && block.checked),
                        offset, offset + run.text.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    offset += run.text.length
                }
            }
            offset = end + 1
        }
        if (needle.isNotEmpty()) {
            val full = e.toString()
            var i = full.indexOf(needle, ignoreCase = true)
            var hits = 0
            while (i >= 0 && hits++ < 250) {
                e.setSpan(SearchHit(if (context.dark) 0xff685515.toInt() else 0xffffe484.toInt()),
                    i, i + needle.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                i = full.indexOf(needle, i + needle.length, true)
            }
        }
        invalidate()
    }

    fun imagesUpdated() {
        loading.clear()
        render()
    }
    override fun onSizeChanged(w:Int,h:Int,oldw:Int,oldh:Int) {
        super.onSizeChanged(w,h,oldw,oldh)
        if (w != oldw) render()
    }
    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val layout = layout ?: return
        var offset = 0
        var seq = 0
        for (block in blocks) {
            if (offset > length()) break
            val line = layout.getLineForOffset(offset)
            val cx = totalPaddingLeft + dp(11).toFloat()
            val y = totalPaddingTop + layout.getLineBaseline(line) - textSize * 0.36f
            brush.color = if (block.checked) amber else context.dim
            brush.style = Paint.Style.FILL
            if (block.type != "ordered") seq = 0
            when(block.type) {
                "ordered" -> {
                    brush.textSize = textSize * .93f
                    canvas.drawText((++seq).toString() + ".", totalPaddingLeft.toFloat(), y + textSize*.36f,brush)
                }
                "bullet" -> canvas.drawCircle(cx, y, dp(3).toFloat(), brush)
                "check" -> {
                    brush.strokeWidth = density * 1.6f
                    if (!block.checked) brush.style = Paint.Style.STROKE
                    canvas.drawCircle(cx, y, dp(10).toFloat(), brush)
                    if (block.checked) {
                        brush.color = Color.WHITE
                        brush.style = Paint.Style.STROKE
                        brush.strokeCap = Paint.Cap.ROUND
                        canvas.drawPath(tick.apply {
                            reset()
                            moveTo(cx-dp(5),y);lineTo(cx-dp(1),y+dp(4));lineTo(cx+dp(5),y-dp(4))
                        },brush)
                    }
                }
            }
            offset += block.plain.length + 1
        }
    }
    private var tapRow = -1
    private var startY = 0f
    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (event.action == MotionEvent.ACTION_DOWN) {
            val p = blocks.point(getOffsetForPosition(event.x,event.y))
            val inside = event.y + scrollY - totalPaddingTop in 0f..layout.height.toFloat()
            tapRow = if (inside && ((blocks[p.row].type == "check" && event.x < paddingLeft+dp(33)) ||
                blocks[p.row].type == "image")) p.row else -1
            startY = event.y
        }
        if (tapRow in blocks.indices && event.action == MotionEvent.ACTION_UP && kotlin.math.abs(event.y-startY) < dp(12)) {
            val index = tapRow
            tapRow = -1
            blocks[index].attachmentId?.let { imageClick(it) } ?: toggle(index)
            return true
        }
        return super.onTouchEvent(event)
    }

    override fun onTextContextMenuItem(id: Int): Boolean = when (id) {
        android.R.id.paste -> super.onTextContextMenuItem(android.R.id.pasteAsPlainText)
        android.R.id.undo -> { undo(); true }
        android.R.id.redo -> { undo(true); true }
        else -> super.onTextContextMenuItem(id)
    }
    override fun onKeyShortcut(keyCode: Int, event: KeyEvent): Boolean {
        if (event.isCtrlPressed) when (keyCode) {
            KeyEvent.KEYCODE_B -> {
                val bold = !activeStyle().bold
                format { it.copy(bold = bold) }
                return true
            }
            KeyEvent.KEYCODE_Z -> { undo(event.isShiftPressed); return true }
            KeyEvent.KEYCODE_ENTER -> { toggle(); return true }
        }
        return super.onKeyShortcut(keyCode, event)
    }
}
