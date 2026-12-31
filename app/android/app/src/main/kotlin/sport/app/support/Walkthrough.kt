package sport.app.support

import android.content.Context
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import sport.kernel.CheckVerdict
import sport.kernel.Checklist
import sport.kernel.ChecklistEntry
import sport.kernel.ChecklistItem
import sport.kernel.SlowFrameVerdict
import sport.kernel.SlowFrames
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 第 1 包的界面走查表：只覆盖应用外壳和探测页（U2 里外壳的部分）。
 * 后面每个安装包会按新增的页面追加条目。
 */
object ShellWalkthrough {
    const val TITLE = "界面走查（第 1 包：外壳与探测页）"

    val items = listOf(
        ChecklistItem("install", "安装", "用手机浏览器下载安装包后能装上。在备注里记下 ColorOS 弹了哪些确认提示"),
        ChecklistItem("tabs", "四个页签", "训练、测评、分析、我的都能点开，当前页签有明显区别，点击区域不小"),
        ChecklistItem("insets", "挖孔与导航条", "标题不被前摄挖孔和状态栏遮挡，页签栏不被底部手势导航条遮挡"),
        ChecklistItem("font", "字体放大", "系统字体调到最大后，每一页的文字不截断、不重叠，按钮上的字完整"),
        ChecklistItem("dark", "深色模式", "切到深色模式后，每一页的文字和图标都看得清"),
        ChecklistItem("back", "返回手势", "从“设备能力探测”用返回手势逐级回到“我的”，再返回回到“训练”，再返回退出"),
        ChecklistItem("rotate", "旋转与后台", "旋转手机、切到后台再回来，停留的页面和已填的内容都还在"),
        ChecklistItem("permission", "相机权限", "第一次点“开始探测”时才申请相机权限。拒绝后有明确提示，可以再次申请"),
        ChecklistItem("progress", "探测进行中", "屏幕保持常亮，能看到正在做第几步，做完后给出三个档位"),
        ChecklistItem("gravity", "重力方向检查", "竖直立起和平放两步都能给出结果"),
        ChecklistItem("report", "报告", "“复制摘要”“分享报告文件”“另存为”三个按钮都可用，文件能发到电脑上"),
        ChecklistItem("crash", "崩溃记录", "在“崩溃记录”里制造一次崩溃，重新打开应用后有提示，内容可以复制"),
    )
}

/** 走查结果存在应用自己的设置文件里，卸载应用即清除。 */
class WalkthroughStore(context: Context) {
    private val app = context.applicationContext
    private val prefs = app.getSharedPreferences("walkthrough-shell", Context.MODE_PRIVATE)

    fun load(): Map<String, ChecklistEntry> {
        val raw = prefs.getString("entries", null) ?: return emptyMap()
        return runCatching {
            val o = JSONObject(raw)
            val out = LinkedHashMap<String, ChecklistEntry>()
            for (key in o.keys()) {
                val e = o.getJSONObject(key)
                val verdict = runCatching { CheckVerdict.valueOf(e.optString("verdict")) }.getOrDefault(CheckVerdict.UNSET)
                out[key] = ChecklistEntry(verdict, e.optString("note"))
            }
            out
        }.getOrDefault(emptyMap())
    }

    fun save(entries: Map<String, ChecklistEntry>) {
        val o = JSONObject()
        for ((key, e) in entries) o.put(key, JSONObject().put("verdict", e.verdict.name).put("note", e.note))
        prefs.edit().putString("entries", o.toString()).apply()
    }

    /** 文字摘要：走查表加各页面的慢帧比例。 */
    fun summary(entries: Map<String, ChecklistEntry>): String {
        val b = StringBuilder()
        val info = runCatching { app.packageManager.getPackageInfo(app.packageName, 0) }.getOrNull()
        b.append("构建 ${info?.longVersionCode ?: "?"} · ${Build.MANUFACTURER} ${Build.MODEL} · Android ${Build.VERSION.RELEASE}\n")
        b.append(Checklist.text(ShellWalkthrough.TITLE, ShellWalkthrough.items, entries))
        b.append("\n\n").append(frameText())
        return b.toString()
    }

    fun frameText(): String {
        val stats = FrameMonitor.snapshot()
        if (stats.isEmpty()) return "慢帧：还没有数据"
        val b = StringBuilder("慢帧（屏幕 ${Math.round(FrameMonitor.refreshRateHz())} Hz，超过两个刷新周期算慢帧，上限 1%）\n")
        for (s in stats) {
            val verdict = when (SlowFrames.verdict(s, cameraPage = false)) {
                SlowFrameVerdict.PASS -> "达标"
                SlowFrameVerdict.FAIL -> "超限"
                SlowFrameVerdict.TOO_FEW -> "帧数太少，不下结论"
            }
            b.append("${s.page}：${s.frames} 帧，慢帧 ${s.slow}（${String.format(Locale.US, "%.2f", s.slowRatio * 100)}%），$verdict\n")
        }
        return b.toString().trimEnd()
    }

    /** 写一份报告文件，返回文件。 */
    fun writeReport(entries: Map<String, ChecklistEntry>): File {
        val now = System.currentTimeMillis()
        val info = runCatching { app.packageManager.getPackageInfo(app.packageName, 0) }.getOrNull()
        val items = JSONArray()
        for (item in ShellWalkthrough.items) {
            val e = entries[item.id] ?: ChecklistEntry()
            items.put(JSONObject().put("id", item.id).put("title", item.title).put("expect", item.expect).put("verdict", e.verdict.name).put("note", e.note))
        }
        val frames = JSONArray()
        for (s in FrameMonitor.snapshot()) frames.put(JSONObject().put("page", s.page).put("frames", s.frames).put("slow", s.slow))
        val s = Checklist.summarize(ShellWalkthrough.items, entries)
        val report = JSONObject().put("schema", 1).put("kind", "walkthrough-shell")
            .put("createdAt", SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US).format(Date(now)))
            .put("build", info?.longVersionCode ?: -1).put("model", "${Build.MANUFACTURER} ${Build.MODEL}").put("android", Build.VERSION.RELEASE)
            .put("fontScale", app.resources.configuration.fontScale.toDouble())
            .put("refreshRateHz", Math.round(FrameMonitor.refreshRateHz()))
            .put("total", s.total).put("passed", s.passed).put("failed", s.failed).put("unset", s.unset)
            .put("items", items).put("slowFrames", frames).put("summary", summary(entries))
        val dir = File(app.filesDir, "reports").apply { mkdirs() }
        val file = File(dir, "walkthrough-${SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date(now))}.json")
        file.writeText(report.toString(2))
        return file
    }
}
