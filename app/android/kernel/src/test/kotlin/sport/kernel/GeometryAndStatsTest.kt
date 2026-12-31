package sport.kernel

import kotlin.math.abs
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 与 Swift 内核的 GeometryAndEditingTests 中对应用例逐项相同。 */
class GeometryAndStatsTest {
    private fun near(a: Double, b: Double, e: Double = 1e-9) = assertTrue(abs(a - b) <= e, "$a 应为 $b")

    @Test
    fun aspectFitRoundTrip() {
        val m = AspectFitMapping.of(Vector2(1080.0, 1920.0), Vector2(390.0, 700.0))!!
        val c = m.toView(Vector2(540.0, 960.0))
        near(c.x, 195.0)
        near(c.y, 350.0)
        for (p in listOf(Vector2(0.0, 0.0), Vector2(1080.0, 1920.0), Vector2(333.0, 777.0))) {
            val q = m.toContent(m.toView(p))
            near(q.x, p.x)
            near(q.y, p.y)
        }
        assertNull(AspectFitMapping.of(Vector2(0.0, 1.0), Vector2(1.0, 1.0)))
    }

    @Test
    fun quarterTurns() {
        val s = Vector2(1920.0, 1080.0)
        assertEquals(QuarterTurn.RIGHT, QuarterTurn.ofMatrix(0.0, 1.0, -1.0, 0.0))
        assertEquals(QuarterTurn.HALF, QuarterTurn.ofMatrix(-1.0, 0.0, 0.0, -1.0))
        assertNull(QuarterTurn.ofMatrix(-1.0, 0.0, 0.0, 1.0), "镜像不处理")
        for (q in QuarterTurn.entries) {
            val d = q.displaySize(s)
            for (p in listOf(Vector2(0.0, 0.0), Vector2(100.0, 200.0), s)) {
                val r = q.toDisplay(p, s)
                assertTrue(r.x >= 0 && r.y >= 0 && r.x <= d.x && r.y <= d.y)
                assertEquals(p, q.toEncoded(r, s))
            }
            // 方向与位置的换算一致。
            val up = q.directionToEncoded(Vector2(0.0, -1.0))
            val a = q.toEncoded(Vector2(500.0, 500.0), s)
            val b = q.toEncoded(Vector2(500.0, 499.0), s)
            near(b.x - a.x, up.x)
            near(b.y - a.y, up.y)
        }
        // 竖持时编码画面的左上角落在显示画面的右上角。
        assertEquals(Vector2(1080.0, 0.0), QuarterTurn.RIGHT.toDisplay(Vector2(0.0, 0.0), s))
        assertEquals(QuarterTurn.LEFT, QuarterTurn.ofDegrees(-90))
        assertEquals(QuarterTurn.RIGHT, QuarterTurn.ofDegrees(450))
        assertNull(QuarterTurn.ofDegrees(45))
    }

    @Test
    fun stats() {
        val x = listOf(2.0, 4.0, 4.0, 4.0, 5.0, 5.0, 7.0, 9.0)
        near(Stats.mean(x), 5.0)
        near(Stats.populationSD(x), 2.0)
        near(Stats.median(x), 4.5)
        near(Stats.median(listOf(3.0, 1.0, 2.0)), 2.0)
        // 最近秩：100 个数的 P95 是第 95 个。
        val h = (1..100).map { it.toDouble() }.shuffled(kotlin.random.Random(1))
        near(Stats.percentile(h, 0.95)!!, 95.0)
        near(Stats.percentile(h, 0.5)!!, 50.0)
        near(Stats.percentile(h, 0.0)!!, 1.0)
        near(Stats.percentile(h, 1.0)!!, 100.0)
        assertNull(Stats.percentile(emptyList(), 0.5))
        // 纯直线没有残差；加上正负交替的 1 后，残差标准差按自由度 n − 2 计算。
        val t = (0 until 10).map { it * 0.1 }
        near(Stats.detrendedSD(t, t.map { 3 + 2 * it })!!, 0.0, 1e-12)
        val y = t.mapIndexed { i, v -> 3 + 2 * v + if (i % 2 == 0) 1.0 else -1.0 }
        val sd = Stats.detrendedSD(t, y)!!
        assertTrue(sd > 1.0 && sd < 1.2, "得到 $sd")
        assertNull(Stats.detrendedSD(listOf(1.0, 1.0, 1.0), listOf(1.0, 2.0, 3.0)))
        assertNull(Stats.detrendedSD(listOf(1.0, 2.0), listOf(1.0, 2.0)))
    }
}
