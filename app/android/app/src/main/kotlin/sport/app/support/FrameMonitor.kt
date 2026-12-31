package sport.app.support

import android.app.Activity
import android.os.Handler
import android.os.HandlerThread
import android.view.FrameMetrics
import android.view.Window
import sport.kernel.PageFrameStats
import sport.kernel.SlowFrames

/**
 * 按页面统计慢帧。慢帧指绘制耗时超过两个刷新周期的帧（《安卓版补充设计》§11.2）。
 * 数字只存在内存里，结束应用就清零。
 */
object FrameMonitor {
    private val lock = Any()
    private val frames = LinkedHashMap<String, LongArray>()
    @Volatile private var page: String = "启动"
    @Volatile private var refreshPeriodNs: Long = 16_666_667L
    private var thread: HandlerThread? = null
    private var listener: Window.OnFrameMetricsAvailableListener? = null

    /** 当前显示的页面。界面每次切换页面时调用。 */
    fun setPage(name: String) {
        page = name
    }

    fun attach(activity: Activity) {
        detach(activity)
        val rate = runCatching { activity.display?.refreshRate }.getOrNull() ?: 60f
        if (rate > 1f) refreshPeriodNs = (1e9 / rate).toLong()
        val t = HandlerThread("frame-monitor").apply { start() }
        val l = Window.OnFrameMetricsAvailableListener { _, metrics, _ ->
            // 每个窗口的第一帧包含布局和资源加载，不代表滑动和切换时的流畅度。
            if (metrics.getMetric(FrameMetrics.FIRST_DRAW_FRAME) == 1L) return@OnFrameMetricsAvailableListener
            val total = metrics.getMetric(FrameMetrics.TOTAL_DURATION)
            synchronized(lock) {
                val entry = frames.getOrPut(page) { LongArray(2) }
                entry[0]++
                if (SlowFrames.isSlow(total, refreshPeriodNs)) entry[1]++
            }
        }
        // 统计只是辅助手段，装不上就不统计，不能因此影响启动。
        if (runCatching { activity.window.addOnFrameMetricsAvailableListener(l, Handler(t.looper)) }.isFailure) {
            t.quitSafely()
            return
        }
        thread = t
        listener = l
    }

    fun detach(activity: Activity) {
        listener?.let { runCatching { activity.window.removeOnFrameMetricsAvailableListener(it) } }
        thread?.quitSafely()
        listener = null
        thread = null
    }

    fun snapshot(): List<PageFrameStats> = synchronized(lock) { frames.map { PageFrameStats(it.key, it.value[0], it.value[1]) } }

    fun refreshRateHz(): Double = 1e9 / refreshPeriodNs

    fun reset() = synchronized(lock) { frames.clear() }
}
