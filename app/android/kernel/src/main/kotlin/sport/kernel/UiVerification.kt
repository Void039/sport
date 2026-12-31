package sport.kernel

/** 界面与交互验证用到的纯逻辑：走查表的汇总和慢帧的判定。规则见《安卓版补充设计》§11.2。 */
enum class CheckVerdict { UNSET, PASS, FAIL }

data class ChecklistItem(val id: String, val title: String, val expect: String)

data class ChecklistEntry(val verdict: CheckVerdict = CheckVerdict.UNSET, val note: String = "")

data class ChecklistSummary(val total: Int, val passed: Int, val failed: Int, val unset: Int) {
    /** 每一条都已经选了通过或不通过。 */
    val complete: Boolean get() = unset == 0 && total > 0
    /** 全部做完且没有不通过的条目。 */
    val allPassed: Boolean get() = complete && failed == 0
}

object Checklist {
    fun summarize(items: List<ChecklistItem>, entries: Map<String, ChecklistEntry>): ChecklistSummary {
        var passed = 0
        var failed = 0
        for (item in items) {
            when (entries[item.id]?.verdict ?: CheckVerdict.UNSET) {
                CheckVerdict.PASS -> passed++
                CheckVerdict.FAIL -> failed++
                CheckVerdict.UNSET -> {}
            }
        }
        return ChecklistSummary(items.size, passed, failed, items.size - passed - failed)
    }

    /** 给人看的文字摘要：先写结论，再逐条列出不通过和有备注的条目。 */
    fun text(title: String, items: List<ChecklistItem>, entries: Map<String, ChecklistEntry>): String {
        val s = summarize(items, entries)
        val b = StringBuilder()
        b.append("$title：共 ${s.total} 条，通过 ${s.passed}，不通过 ${s.failed}，未做 ${s.unset}\n")
        for (item in items) {
            val e = entries[item.id] ?: ChecklistEntry()
            val mark = when (e.verdict) {
                CheckVerdict.PASS -> "通过"
                CheckVerdict.FAIL -> "不通过"
                CheckVerdict.UNSET -> "未做"
            }
            b.append("[$mark] ${item.title}")
            if (e.note.isNotBlank()) b.append("　备注：${e.note.trim()}")
            b.append("\n")
        }
        return b.toString().trimEnd()
    }
}

data class PageFrameStats(val page: String, val frames: Long, val slow: Long) {
    val slowRatio: Double get() = if (frames > 0) slow.toDouble() / frames else 0.0
}

enum class SlowFrameVerdict { PASS, FAIL, TOO_FEW }

object SlowFrames {
    /** 录制页和回放页的上限是 2%，其余页面 1%。 */
    const val LIMIT_CAMERA_PAGES = 0.02
    const val LIMIT_OTHER_PAGES = 0.01
    /** 少于这么多帧不下结论。工程设计值：按 1% 的上限，300 帧里允许 3 帧。 */
    const val MIN_FRAMES = 300L

    /** 慢帧：绘制耗时超过两个刷新周期。 */
    fun isSlow(totalNs: Long, refreshPeriodNs: Long): Boolean = refreshPeriodNs > 0 && totalNs > 2 * refreshPeriodNs

    fun limit(cameraPage: Boolean): Double = if (cameraPage) LIMIT_CAMERA_PAGES else LIMIT_OTHER_PAGES

    fun verdict(stats: PageFrameStats, cameraPage: Boolean): SlowFrameVerdict = when {
        stats.frames < MIN_FRAMES -> SlowFrameVerdict.TOO_FEW
        stats.slowRatio <= limit(cameraPage) -> SlowFrameVerdict.PASS
        else -> SlowFrameVerdict.FAIL
    }
}
