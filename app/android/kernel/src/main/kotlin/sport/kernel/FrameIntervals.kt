package sport.kernel

import kotlin.math.abs
import kotlin.math.roundToInt

/** 一段实拍的帧间隔统计。时间单位是毫秒。 */
data class FrameIntervalReport(
    /** 收到的总帧数，含被略去的开头部分。 */
    val received: Int,
    /** 参与统计的帧数。 */
    val counted: Int,
    val measuredFps: Double,
    val meanMs: Double,
    val sdMs: Double,
    val medianMs: Double,
    val p95Ms: Double,
    val maxMs: Double,
    /** 去掉丢帧造成的长间隔后，其余间隔的标准差。不足两个间隔时为 null。 */
    val jitterSdMs: Double?,
    /** 超过 1.5 个周期的间隔个数。 */
    val longIntervals: Int,
    /** 按长间隔折算出的缺失帧数。 */
    val missingFrames: Int,
    /** 实际帧数占应有帧数的百分比。 */
    val deliveredPercent: Double,
    /** 中位间隔是否在目标周期的 ±2% 内。 */
    val onRate: Boolean,
    val pass: Boolean,
)

object FrameIntervals {
    /** 开头略去的比例，留给相机稳定。 */
    const val WARMUP_FRACTION = 0.1
    const val MIN_DELIVERED = 0.99
    const val MAX_P95_PERIODS = 1.5
    /** 去掉丢帧后帧间隔标准差的上限。《安卓版补充设计》§2.3 新增的工程设计值。 */
    const val MAX_JITTER_SD_MS = 0.2
    const val RATE_TOLERANCE = 0.02

    /**
     * @param timestampsNs 各帧的时间戳，纳秒，不要求有序。
     * @return 帧数不足 10 帧时返回 null。
     */
    fun evaluate(timestampsNs: List<Long>, fps: Int): FrameIntervalReport? {
        val sorted = timestampsNs.sorted()
        val times = sorted.drop((sorted.size * WARMUP_FRACTION).toInt())
        if (times.size < 10 || fps <= 0) return null
        val period = 1000.0 / fps
        val intervals = (1 until times.size).map { (times[it] - times[it - 1]) / 1e6 }
        val normal = intervals.filter { it < MAX_P95_PERIODS * period }
        val missing = intervals.sumOf { ((it / period).roundToInt() - 1).coerceAtLeast(0) }
        val expected = times.size + missing
        val spanSeconds = (times.last() - times.first()) / 1e9
        val median = Stats.median(intervals)
        val p95 = Stats.percentile(intervals, 0.95) ?: return null
        val jitter = if (normal.size >= 2) Stats.populationSD(normal) else null
        val onRate = abs(median - period) <= RATE_TOLERANCE * period
        val pass = onRate && times.size >= MIN_DELIVERED * expected && p95 <= MAX_P95_PERIODS * period &&
            jitter != null && jitter <= MAX_JITTER_SD_MS
        return FrameIntervalReport(
            received = sorted.size, counted = times.size,
            measuredFps = if (spanSeconds > 0) (times.size - 1) / spanSeconds else 0.0,
            meanMs = Stats.mean(intervals), sdMs = Stats.populationSD(intervals), medianMs = median, p95Ms = p95, maxMs = intervals.max(),
            jitterSdMs = jitter, longIntervals = intervals.size - normal.size, missingFrames = missing,
            deliveredPercent = 100.0 * times.size / expected, onRate = onRate, pass = pass,
        )
    }
}
