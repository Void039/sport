package sport.kernel

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class FrameIntervalsTest {
    /** 生成 n 帧，周期 periodNs，可指定丢掉的帧号和每帧的抖动。 */
    private fun frames(n: Int, periodNs: Long, dropped: Set<Int> = emptySet(), jitterNs: (Int) -> Long = { 0L }): List<Long> =
        (0 until n).filter { it !in dropped }.map { 1_000_000_000L + it * periodNs + jitterNs(it) }

    private val p60 = 16_666_667L

    @Test
    fun steadySixty() {
        val r = assertNotNull(FrameIntervals.evaluate(frames(600, p60), 60))
        assertEquals(600, r.received)
        assertEquals(540, r.counted)
        assertTrue(r.pass)
        assertTrue(kotlin.math.abs(r.measuredFps - 60.0) < 1e-3)
        assertEquals(0, r.missingFrames)
        assertEquals(100.0, r.deliveredPercent)
        // 乱序输入结果相同。
        assertEquals(r, FrameIntervals.evaluate(frames(600, p60).shuffled(java.util.Random(1)), 60))
    }

    @Test
    fun droppedFrames() {
        // 540 帧里丢 3 帧（0.56%）：仍达标。
        val few = assertNotNull(FrameIntervals.evaluate(frames(600, p60, setOf(100, 200, 300)), 60))
        assertEquals(3, few.missingFrames)
        assertEquals(3, few.longIntervals)
        assertTrue(few.pass)
        // 丢 12 帧（超过 1%）：不达标。
        val many = assertNotNull(FrameIntervals.evaluate(frames(600, p60, (100 until 592 step 41).toSet()), 60))
        assertEquals(12, many.missingFrames)
        assertFalse(many.pass)
        // 连丢两帧算两帧。
        val pair = assertNotNull(FrameIntervals.evaluate(frames(600, p60, setOf(100, 101)), 60))
        assertEquals(2, pair.missingFrames)
        assertEquals(1, pair.longIntervals)
    }

    @Test
    fun jitterAndRate() {
        // 交替 ±0.15 ms：间隔交替变化 ±0.3 ms，标准差 0.3 ms，超过 0.2 ms。
        val shaky = assertNotNull(FrameIntervals.evaluate(frames(600, p60) { if (it % 2 == 0) 150_000L else -150_000L }, 60))
        assertTrue(kotlin.math.abs(shaky.jitterSdMs!! - 0.3) < 1e-6)
        assertFalse(shaky.pass)
        // 交替 ±0.05 ms：标准差 0.1 ms，达标。
        val calm = assertNotNull(FrameIntervals.evaluate(frames(600, p60) { if (it % 2 == 0) 50_000L else -50_000L }, 60))
        assertTrue(kotlin.math.abs(calm.jitterSdMs!! - 0.1) < 1e-6)
        assertTrue(calm.pass)
        // 要 60 给 30：每个间隔都是两个周期。
        val half = assertNotNull(FrameIntervals.evaluate(frames(300, 2 * p60), 60))
        assertFalse(half.onRate)
        assertFalse(half.pass)
        // 240 fps 稳定。
        assertTrue(assertNotNull(FrameIntervals.evaluate(frames(2400, 4_166_667L), 240)).pass)
        // 帧太少。
        assertNull(FrameIntervals.evaluate(frames(10, p60), 60))
        assertNull(FrameIntervals.evaluate(emptyList(), 60))
    }
}
