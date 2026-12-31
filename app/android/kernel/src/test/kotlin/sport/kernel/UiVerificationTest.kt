package sport.kernel

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class UiVerificationTest {
    private val items = listOf(ChecklistItem("a", "甲", "预期甲"), ChecklistItem("b", "乙", "预期乙"), ChecklistItem("c", "丙", "预期丙"))

    @Test
    fun checklistSummary() {
        val none = Checklist.summarize(items, emptyMap())
        assertEquals(ChecklistSummary(3, 0, 0, 3), none)
        assertFalse(none.complete)
        val partial = Checklist.summarize(items, mapOf("a" to ChecklistEntry(CheckVerdict.PASS), "b" to ChecklistEntry(CheckVerdict.FAIL, "被遮挡")))
        assertEquals(ChecklistSummary(3, 1, 1, 1), partial)
        assertFalse(partial.complete)
        val failed = Checklist.summarize(items, items.associate { it.id to ChecklistEntry(if (it.id == "b") CheckVerdict.FAIL else CheckVerdict.PASS) })
        assertTrue(failed.complete)
        assertFalse(failed.allPassed)
        val all = Checklist.summarize(items, items.associate { it.id to ChecklistEntry(CheckVerdict.PASS) })
        assertTrue(all.allPassed)
        // 表里没有的条目不计数。
        assertEquals(none, Checklist.summarize(items, mapOf("zzz" to ChecklistEntry(CheckVerdict.PASS))))
        assertFalse(Checklist.summarize(emptyList(), emptyMap()).complete)
    }

    @Test
    fun checklistText() {
        val text = Checklist.text("外壳走查", items, mapOf("a" to ChecklistEntry(CheckVerdict.PASS), "b" to ChecklistEntry(CheckVerdict.FAIL, " 被遮挡 ")))
        assertEquals("外壳走查：共 3 条，通过 1，不通过 1，未做 1\n[通过] 甲\n[不通过] 乙　备注：被遮挡\n[未做] 丙", text)
    }

    @Test
    fun slowFrames() {
        val period120 = 8_333_333L
        assertFalse(SlowFrames.isSlow(16_000_000L, period120))
        assertFalse(SlowFrames.isSlow(2 * period120, period120))
        assertTrue(SlowFrames.isSlow(2 * period120 + 1, period120))
        assertFalse(SlowFrames.isSlow(50_000_000L, 0))
        assertEquals(SlowFrameVerdict.TOO_FEW, SlowFrames.verdict(PageFrameStats("我的", 299, 0), false))
        assertEquals(SlowFrameVerdict.PASS, SlowFrames.verdict(PageFrameStats("我的", 300, 3), false))
        assertEquals(SlowFrameVerdict.FAIL, SlowFrames.verdict(PageFrameStats("我的", 300, 4), false))
        // 同样的比例，录制页按 2% 判。
        assertEquals(SlowFrameVerdict.PASS, SlowFrames.verdict(PageFrameStats("录制", 300, 6), true))
        assertEquals(SlowFrameVerdict.FAIL, SlowFrames.verdict(PageFrameStats("录制", 300, 7), true))
        assertEquals(0.0, PageFrameStats("空", 0, 0).slowRatio)
    }
}
