package plus.aimo.jotfinch

import android.content.Context
import android.view.*
import android.widget.FrameLayout
import kotlin.math.abs

class CardSwipe(context: Context, private val face: View) : FrameLayout(context) {
    private val under = context.label("", 15f, android.graphics.Color.WHITE, true)
    private val slop = ViewConfiguration.get(context).scaledTouchSlop
    private var x0 = 0f
    private var y0 = 0f
    private var tracking = false
    private var pinned = false
    var swipe: ((Boolean) -> Unit)? = null

    init {
        under.pad(14)
        addView(under)
        addView(face, LayoutParams(MATCH, WRAP))
    }

    fun bind(pin: Boolean) {
        pinned = pin
        under.visibility = INVISIBLE
        face.animate().cancel()
        face.translationX = 0f
        tracking = false
    }

    override fun onInterceptTouchEvent(event: MotionEvent): Boolean {
        if (swipe == null) return false
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> { x0 = event.x; y0 = event.y; tracking = false }
            MotionEvent.ACTION_MOVE -> {
                val delta = abs(event.x - x0)
                if (delta > slop && delta > abs(event.y - y0) * 1.6f) {
                    parent.requestDisallowInterceptTouchEvent(true)
                    face.animate().cancel()
                    tracking = true
                    return true
                }
            }
        }
        return false
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (!tracking) return super.onTouchEvent(event)
        val dx = event.x - x0
        if (event.actionMasked == MotionEvent.ACTION_MOVE) {
            under.visibility = VISIBLE
            under.gravity = Gravity.CENTER_VERTICAL or if (dx > 0) Gravity.START else Gravity.END
            under.text = if (dx < 0) "最近删除" else if (pinned) "取消置顶" else "置顶"
            under.background = context.shape(if (dx > 0) HIGHLIGHT else 0xffcf4742.toInt(), 17)
            face.translationX = dx.coerceIn(-width * .56f, width * .56f)
        }
        if (event.actionMasked == MotionEvent.ACTION_UP || event.actionMasked == MotionEvent.ACTION_CANCEL) {
            tracking = false
            parent.requestDisallowInterceptTouchEvent(false)
            face.animate().translationX(0f).setDuration(145).withEndAction { under.visibility = INVISIBLE }.start()
            if (event.actionMasked == MotionEvent.ACTION_UP && abs(dx) > minOf(context.dp(90).toFloat(), width * .30f)) {
                swipe?.invoke(dx > 0)
            }
        }
        return true
    }
}
