package plus.aimo.jotfinch

import android.app.Dialog
import android.content.Context
import android.graphics.*
import android.view.*
import kotlin.math.max
import kotlin.math.min

class ZoomPicture(context: Context, private val bitmap: Bitmap) : View(context) {
    private val brush = Paint(Paint.FILTER_BITMAP_FLAG)
    private var zoom = 1f
    private var x = 0f
    private var y = 0f
    private val fit get() = min(width.toFloat() / bitmap.width, height.toFloat() / bitmap.height)
    private val scaling = ScaleGestureDetector(context, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(detector: ScaleGestureDetector): Boolean {
            update(zoom * detector.scaleFactor, detector.focusX, detector.focusY)
            return true
        }
    })
    private val gestures = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onDown(e: MotionEvent) = true
        override fun onSingleTapConfirmed(e: MotionEvent) = performClick()
        override fun onDoubleTap(e: MotionEvent): Boolean {
            update(if (zoom > 1.1f) 1f else 2.75f, e.x, e.y)
            return true
        }
        override fun onScroll(e1: MotionEvent?, e2: MotionEvent, distanceX: Float, distanceY: Float): Boolean {
            if (scaling.isInProgress) return false
            x -= distanceX
            y -= distanceY
            clamp()
            return true
        }
    })

    init { contentDescription = "图片，双击或双指缩放" }

    private fun update(value: Float, focusX: Float, focusY: Float) {
        val next = value.coerceIn(1f, 8f)
        val ratio = next / zoom
        x += (focusX - width/2f - x) * (1f - ratio)
        y += (focusY - height/2f - y) * (1f - ratio)
        zoom = next
        clamp()
    }

    fun step(direction: Float) = update(zoom * direction, width / 2f, height / 2f)
    private fun clamp() {
        val horizontal = max(0f, (bitmap.width * fit * zoom - width) / 2f)
        val vertical = max(0f, (bitmap.height * fit * zoom - height) / 2f)
        x = x.coerceIn(-horizontal, horizontal)
        y = y.coerceIn(-vertical, vertical)
        invalidate()
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        scaling.onTouchEvent(event)
        gestures.onTouchEvent(event)
        return true
    }

    override fun performClick(): Boolean {
        super.performClick()
        return true
    }

    override fun onDraw(canvas: Canvas) {
        canvas.translate(width / 2f + x, height / 2f + y)
        canvas.scale(fit * zoom, fit * zoom)
        canvas.drawBitmap(bitmap, -bitmap.width / 2f, -bitmap.height / 2f, brush)
    }
}

fun Context.pictureDialog(bitmap: Bitmap, copy: () -> Unit, export: () -> Unit): Dialog {
    val dialog = Dialog(this, android.R.style.Theme_Material_NoActionBar)
    val photo = ZoomPicture(this, bitmap)
    val layout = column().apply {
        setBackgroundColor(Color.BLACK)
        item(photo, MATCH, 0, 1f)
        item(row().apply {
            fun option(name: String, desc: String = name, click: () -> Unit) {
                item(label(name, 16f, Color.WHITE).apply {
                    contentDescription = desc
                    gravity = Gravity.CENTER
                    background = tap()
                    setOnClickListener { click() }
                }, 0, 54, 1f)
            }
            option("关闭") { dialog.dismiss() }
            option("−", "缩小") { photo.step(.65f) }
            option("＋", "放大") { photo.step(1.6f) }
            option("复制", "复制图片", copy)
            option("另存为", "图片另存为", export)
        }, MATCH)
    }
    layout.setOnApplyWindowInsetsListener { view, inset ->
        if (android.os.Build.VERSION.SDK_INT >= 30) {
            val p = inset.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            view.setPadding(p.left, p.top, p.right, p.bottom)
        }
        inset
    }
    dialog.setContentView(layout)
    return dialog
}
