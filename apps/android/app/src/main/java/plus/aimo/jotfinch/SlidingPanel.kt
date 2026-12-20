package plus.aimo.jotfinch

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Rect
import android.os.Build
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.animation.DecelerateInterpolator
import android.widget.FrameLayout
import kotlin.math.abs

/** The list and its scrim move together so only the trailing edge remains visible. */
open class SlidingPanel(context: Context) : FrameLayout(context) {
    protected val content = FrameLayout(context)
    protected val panel = context.column()
    private val shade = View(context).apply {
        setBackgroundColor(if (context.dark) 0x78000000 else 0x32000000)
        contentDescription = "关闭侧栏"
        setOnClickListener { drawer(false) }
    }
    private val config = ViewConfiguration.get(context)
    private var drag = false
    private var eligible = false
    private var startX = 0f
    private var startY = 0f
    private var initial = 0f
    private var startTime = 0L
    private var fraction = 0f
    private var animator: ValueAnimator? = null
    var drawerOpen = false
        private set
    var onOpening: () -> Unit = {}
    protected var toggle: View? = null

    init {
        setBackgroundColor(context.paper)
        addView(content)
        addView(shade)
        addView(panel)
        panel.setBackgroundColor(context.paper)
        panel.isClickable = true
        progress(0f)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        panel.layoutParams.width = (MeasureSpec.getSize(widthMeasureSpec) * .78f).toInt().coerceAtMost(context.dp(410))
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        progress(fraction)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        if (Build.VERSION.SDK_INT >= 29) {
            systemGestureExclusionRects = listOf(Rect(0, h/2 - context.dp(96), context.dp(26), h/2 + context.dp(96)))
        }
    }

    private fun progress(value: Float) {
        fraction = value.coerceIn(0f, 1f)
        val offset = panel.measuredWidth * fraction
        toggle?.alpha = (1f - fraction * 3f).coerceAtLeast(0f)
        panel.translationX = offset - panel.measuredWidth
        content.translationX = offset
        shade.translationX = offset
        shade.alpha = fraction
        shade.visibility = if (fraction > 0f) VISIBLE else GONE
        content.importantForAccessibility = if (fraction > 0f) IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            else IMPORTANT_FOR_ACCESSIBILITY_AUTO
        panel.importantForAccessibility = if (fraction == 0f) IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            else IMPORTANT_FOR_ACCESSIBILITY_AUTO
    }

    fun drawer(open: Boolean, animate: Boolean = true) {
        animator?.cancel()
        drawerOpen = open
        if (open) onOpening()
        val target = if (open) 1f else 0f
        if (!animate || fraction == target) {
            progress(target)
            return
        }
        animator = ValueAnimator.ofFloat(fraction, target).apply {
            duration = (95 + abs(fraction - target) * 155).toLong()
            interpolator = DecelerateInterpolator(1.6f)
            addUpdateListener { progress(it.animatedValue as Float) }
            start()
        }
    }

    override fun onInterceptTouchEvent(e: MotionEvent): Boolean {
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                startX = e.x
                startY = e.y
                startTime = e.eventTime
                initial = fraction
                eligible = drawerOpen || startX < context.dp(32)
                drag = false
            }
            MotionEvent.ACTION_MOVE -> if (eligible) {
                val dx = e.x - startX
                val dy = abs(e.y - startY)
                if (dy > config.scaledTouchSlop && dy > abs(dx)) eligible = false
                else if (abs(dx) > config.scaledTouchSlop && abs(dx) > dy * 1.3f && (drawerOpen || dx > 0)) {
                    animator?.cancel()
                    drag = true
                    if (!drawerOpen) onOpening()
                    return true
                }
            }
        }
        return super.onInterceptTouchEvent(e)
    }

    override fun onTouchEvent(e: MotionEvent): Boolean {
        if (!drag) return super.onTouchEvent(e)
        val dx = e.x - startX
        when (e.actionMasked) {
            MotionEvent.ACTION_MOVE -> progress(initial + dx / panel.measuredWidth.coerceAtLeast(1))
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                val fast = abs(dx) > context.dp(42) && e.eventTime - startTime < 350
                drag = false
                drawer(when {
                    e.actionMasked == MotionEvent.ACTION_CANCEL -> drawerOpen
                    fast -> dx > 0
                    else -> fraction > .5f
                })
            }
        }
        return true
    }

    override fun onDetachedFromWindow() {
        animator?.cancel()
        super.onDetachedFromWindow()
    }
}
