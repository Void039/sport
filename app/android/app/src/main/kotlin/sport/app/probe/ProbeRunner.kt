package sport.app.probe

import android.Manifest
import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.hardware.Sensor
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.os.Build
import android.os.PowerManager
import android.util.Size
import org.json.JSONArray
import org.json.JSONObject
import sport.kernel.AudioFacts
import sport.kernel.AudioTier
import sport.kernel.CameraFacts
import sport.kernel.CameraTier
import sport.kernel.CapabilityTiers
import sport.kernel.HighSpeedFacts
import sport.kernel.HighSpeedTier
import sport.kernel.NormalModeFacts
import sport.kernel.TierDecision
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.abs

/** 一次探测的结果：三个档位、给人看的摘要、完整报告文件。 */
class ProbeResult(
    val cameraTier: String?,
    val highSpeedTier: String?,
    val audioTier: String,
    val summary: String,
    val file: File,
) {
    companion object {
        /** 从已保存的报告恢复，用于重新打开应用后继续分享。文件读不出来时返回 null。 */
        fun load(file: File): ProbeResult? = runCatching {
            val o = JSONObject(file.readText())
            val tiers = o.getJSONObject("tiers")
            fun code(key: String): String? = tiers.optJSONObject(key)?.optString("code")?.ifEmpty { null }
            ProbeResult(code("camera"), code("highSpeed"), code("audio") ?: "—", o.getString("summary"), file)
        }.getOrNull()
    }
}

/**
 * 能力探测（V0）。整个过程在调用它的后台线程上同步执行，约 1.5 分钟。
 * 每一步都单独容错：某一步出错只记在报告里，不影响其余步骤。
 */
class ProbeRunner(private val context: Context) {
    companion object {
        const val RUN_SECONDS = 10.0
        /** 手动曝光实拍用的曝光时间：4 ms，杠铃常规动作的上限。 */
        const val MANUAL_EXPOSURE_NS = 4_000_000L
        val steps = listOf(
            "机型与系统", "相机特性", "编码器", "传感器", "音频（会响两声很轻的提示音）",
            "1080p 60 fps 自动曝光实拍", "1080p 60 fps 手动曝光实拍", "720p 60 fps 自动曝光实拍", "720p 60 fps 手动曝光实拍",
            "240 fps 高速实拍", "120 fps 高速实拍", "分档并保存报告",
        )
        fun reportsDir(context: Context): File = File(context.filesDir, "reports").apply { mkdirs() }
        fun latestReport(context: Context): File? =
            reportsDir(context).listFiles { f -> f.name.startsWith("probe-") && f.name.endsWith(".json") }?.maxByOrNull { it.name }
    }

    private val manager = context.getSystemService(CameraManager::class.java)
    private val power = context.getSystemService(PowerManager::class.java)

    fun run(gravityChecks: JSONObject?, onStep: (index: Int, title: String) -> Unit): ProbeResult {
        val started = System.currentTimeMillis()
        val report = JSONObject().put("schema", 1).put("kind", "probe-v0")
        val errors = JSONArray()
        var step = 0
        fun <T> stage(block: () -> T): T? {
            val title = steps[step]
            onStep(step, title)
            step++
            return try {
                block()
            } catch (e: Throwable) {
                errors.put(JSONObject().put("step", title).put("error", e.toString()))
                null
            }
        }

        report.put("app", appInfo())
        report.put("startedAt", stamp("yyyy-MM-dd HH:mm:ss", started))
        val thermalBefore = power.currentThermalStatus
        report.opt("device", stage { DeviceProbe.collect(context) })
        report.opt("cameras", stage { CameraStaticProbe.collect(manager) })
        report.opt("codecs", stage { CodecProbe.collect() })
        val sensors = SensorProbe(context)
        stage {
            report.put("sensors", sensors.describe())
            report.opt("gravityAtStart", sensors.sample(Sensor.TYPE_GRAVITY, 1.0)?.toJson())
        }
        report.opt("gravityChecks", gravityChecks)
        val audio = stage { AudioProbe(context).collect() }
        report.opt("audio", audio)

        // 实拍。没有相机权限时这几步全部跳过，档位记为未判定。
        val permitted = context.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
        val id = runCatching { CameraStaticProbe.mainBackCamera(manager) }.getOrNull()
        val c = id?.let { runCatching { manager.getCameraCharacteristics(it) }.getOrNull() }
        report.put("cameraPermission", permitted).opt("liveCamera", id)
        val runs = JSONArray()
        val live = CameraLiveProbe(context)
        val map = c?.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
        val manualSensor = c != null && CameraStaticProbe.hasCapability(c, CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_SENSOR)
        val normal = HashMap<String, JSONObject>()
        try {
            for (size in listOf(Size(1920, 1080), Size(1280, 720))) {
                for (manual in listOf(false, true)) {
                    val key = "${size.height}${if (manual) "m" else "a"}"
                    val listed = map?.getOutputSizes(ImageFormat.YUV_420_888)?.contains(size) == true
                    val result = stage {
                        when {
                            id == null || c == null -> skipped("normal", size, 60, "没有找到后置相机")
                            !permitted -> skipped("normal", size, 60, "没有相机权限")
                            !listed -> skipped("normal", size, 60, "设备没有列出这个逐帧输出尺寸")
                            manual && !manualSensor -> skipped("normal", size, 60, "设备没有声明手动传感器能力")
                            else -> live.runNormal(id, c, size, 60, manual, MANUAL_EXPOSURE_NS, RUN_SECONDS)
                        }
                    } ?: skipped("normal", size, 60, "这一步出错，见 errors")
                    result.put("manualExposure", manual)
                    runs.put(result)
                    normal[key] = result
                }
            }
            val high = HashMap<Int, JSONObject>()
            for (fps in listOf(240, 120)) {
                val size = highSpeedSize(map?.highSpeedVideoSizes, fps) { s -> runCatching { map?.getHighSpeedVideoFpsRangesFor(s) }.getOrNull() }
                val result = stage {
                    when {
                        id == null || c == null -> skipped("highSpeed", null, fps, "没有找到后置相机")
                        size == null -> skipped("highSpeed", null, fps, "受限高速会话没有列出 720p 及以上的固定 $fps fps")
                        !permitted -> skipped("highSpeed", size, fps, "没有相机权限")
                        else -> live.runHighSpeed(id, size, fps, RUN_SECONDS)
                    }
                } ?: skipped("highSpeed", size, fps, "这一步出错，见 errors")
                result.put("listed", size != null)
                runs.put(result)
                high[fps] = result
            }
            report.put("runs", runs)

            onStep(step, steps[step])
            val thermalAfter = power.currentThermalStatus
            report.put("thermal", JSONObject().put("before", thermalBefore).put("after", thermalAfter))

            // 分档。
            val cameraDecision = if (c == null || !permitted) null else CapabilityTiers.camera(cameraFacts(c, map, normal, manualSensor))
            val highDecision = if (c == null || !permitted) null else CapabilityTiers.highSpeed(HighSpeedFacts(
                listed240 = high[240]?.optBoolean("listed") == true, medianIntervalMs240 = highSpeedMedian(high[240]),
                listed120 = high[120]?.optBoolean("listed") == true, medianIntervalMs120 = highSpeedMedian(high[120]),
            ))
            val granted = audio?.optJSONArray("tracks")?.let { t -> (0 until t.length()).any { t.getJSONObject(it).optBoolean("lowLatencyGranted") } } == true
            val audioDecision = CapabilityTiers.audio(AudioFacts(audio?.optBoolean("featureLowLatency") == true, granted))
            val tiers = JSONObject()
            tiers.opt("camera", cameraDecision?.let { tierJson(it.tier.code, it.tier.plan, it.reasons) })
            tiers.opt("highSpeed", highDecision?.let { tierJson(it.tier.code, it.tier.plan, it.reasons) })
            tiers.put("audio", tierJson(audioDecision.tier.code, audioDecision.tier.plan, audioDecision.reasons))
            report.put("tiers", tiers).put("errors", errors)
            report.num("durationSeconds", (System.currentTimeMillis() - started) / 1000.0)

            val summary = summarize(report, cameraDecision, highDecision, audioDecision, normal, high, permitted)
            report.put("summary", summary)
            val file = File(reportsDir(context), "probe-${stamp("yyyyMMdd-HHmmss", started)}.json")
            file.writeText(report.toString(2))
            return ProbeResult(cameraDecision?.tier?.code, highDecision?.tier?.code, audioDecision.tier.code, summary, file)
        } finally {
            live.close()
        }
    }

    private fun appInfo(): JSONObject {
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        val debuggable = context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0
        return JSONObject().put("applicationId", context.packageName).opt("versionName", info.versionName)
            .put("build", info.longVersionCode).put("debuggable", debuggable)
    }

    private fun skipped(kind: String, size: Size?, fps: Int, reason: String): JSONObject =
        JSONObject().put("kind", kind).opt("size", size?.text()).put("fps", fps).put("skipped", reason)

    private fun tierJson(code: String, plan: String, reasons: List<String>): JSONObject =
        JSONObject().put("code", code).put("plan", plan).put("reasons", reasons.toJson())

    /** 受限高速会话里支持固定 fps 的尺寸，只看 720p 及以上，优先 1280x720，其次取最小的。 */
    private fun highSpeedSize(sizes: Array<Size>?, fps: Int, ranges: (Size) -> Array<android.util.Range<Int>>?): Size? {
        val usable = (sizes ?: emptyArray()).filter { s -> s.height >= 720 && ranges(s)?.any { it.lower == fps && it.upper == fps } == true }
        return usable.firstOrNull { it.width == 1280 && it.height == 720 } ?: usable.minByOrNull { it.width * it.height }
    }

    /** 高速实拍的中位帧间隔：以编码器输出的时间戳为准，没有时退回相机逐帧上报的时间戳。 */
    private fun highSpeedMedian(run: JSONObject?): Double? {
        if (run == null || run.has("skipped")) return null
        for (key in listOf("encoded", "frames")) {
            val v = run.optJSONObject(key)?.optDouble("medianIntervalMs", Double.NaN) ?: Double.NaN
            if (!v.isNaN()) return v
        }
        return null
    }

    private fun cameraFacts(
        c: CameraCharacteristics, map: android.hardware.camera2.params.StreamConfigurationMap?, runs: Map<String, JSONObject>, manualSensor: Boolean,
    ): CameraFacts {
        fun mode(size: Size, auto: JSONObject?, manual: JSONObject?): NormalModeFacts {
            val listed = map?.getOutputSizes(ImageFormat.YUV_420_888)?.contains(size) == true
            val minNs = if (listed) runCatching { map?.getOutputMinFrameDuration(ImageFormat.YUV_420_888, size) }.getOrNull() else null
            val requested = manual?.optDouble("requestedExposureMs", Double.NaN) ?: Double.NaN
            val reported = manual?.optDouble("exposureMsMedian", Double.NaN) ?: Double.NaN
            return NormalModeFacts(
                minFrameMs = minNs?.takeIf { it > 0 }?.let { it / 1e6 },
                autoRunPass = auto?.optJSONObject("frames")?.optBoolean("pass") == true,
                manualRunPass = manual?.optJSONObject("frames")?.optBoolean("pass") == true,
                manualExposureError = if (requested.isNaN() || reported.isNaN() || requested <= 0) null else abs(reported - requested) / requested,
            )
        }
        return CameraFacts(
            fixed60Listed = c.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)?.any { it.lower == 60 && it.upper == 60 } == true,
            manualSensor = manualSensor,
            exposureMinMs = c.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)?.lower?.let { it / 1e6 },
            p1080 = mode(Size(1920, 1080), runs["1080a"], runs["1080m"]),
            p720 = mode(Size(1280, 720), runs["720a"], runs["720m"]),
        )
    }

    private fun summarize(
        report: JSONObject, camera: TierDecision<CameraTier>?, high: TierDecision<HighSpeedTier>?, audio: TierDecision<AudioTier>,
        normal: Map<String, JSONObject>, highRuns: Map<Int, JSONObject>, permitted: Boolean,
    ): String {
        val b = StringBuilder()
        val app = report.getJSONObject("app")
        val d = report.optJSONObject("device")
        b.append("设备能力探测（V0）\n")
        b.append("构建 ${app.opt("build")}（${app.opt("versionName")}）· ${report.opt("startedAt")}\n")
        if (d != null) {
            b.append("${d.opt("manufacturer")} ${d.opt("model")} · Android ${d.opt("androidRelease")}（API ${d.opt("sdk")}）")
            d.optString("colorOS").takeIf { it.isNotEmpty() && it != "null" }?.let { b.append(" · ColorOS $it") }
            b.append(" · ${d.opt("socModel")}\n")
        }
        b.append("\n")
        if (!permitted) b.append("没有相机权限，实拍没有做，相机和高速档位未判定。\n\n")

        b.append("相机档位：${camera?.let { "${it.tier.code}　${it.tier.plan}" } ?: "未判定"}\n")
        for ((key, name) in listOf("1080a" to "1080p 自动曝光", "1080m" to "1080p 手动曝光", "720a" to "720p 自动曝光", "720m" to "720p 手动曝光")) {
            b.append("  $name：${runLine(normal[key], "frames")}\n")
        }
        camera?.reasons?.forEach { b.append("  · $it\n") }

        b.append("高速档位：${high?.let { "${it.tier.code}　${it.tier.plan}" } ?: "未判定"}\n")
        for (fps in listOf(240, 120)) b.append("  $fps fps：${runLine(highRuns[fps], "encoded")}\n")
        high?.reasons?.forEach { b.append("  · $it\n") }

        b.append("音频档位：${audio.tier.code}　${audio.tier.plan}\n")
        report.optJSONObject("audio")?.let { a ->
            b.append("  声明低延迟：${yes(a.optBoolean("featureLowLatency"))}，原生采样率 ${a.opt("nativeSampleRate")} Hz，每缓冲 ${a.opt("framesPerBuffer")} 帧\n")
            val tracks = a.optJSONArray("tracks")
            for (i in 0 until (tracks?.length() ?: 0)) {
                val t = tracks!!.getJSONObject(i)
                val name = if (t.optString("usage") == "media") "媒体用途" else "导航播报用途"
                if (t.has("error")) b.append("  $name：出错 ${t.opt("error")}\n")
                else b.append("  $name：低延迟音轨${if (t.optBoolean("lowLatencyGranted")) "被接受" else "未被接受"}，系统估计输出延迟 ${ms(t, "warmLatencyMs")}（预热后），首次出声 ${ms(t, "coldStartMs")}\n")
            }
        }
        audio.reasons.forEach { b.append("  · $it\n") }

        b.append("其他\n")
        report.optJSONObject("gravityAtStart")?.let { g ->
            b.append("  重力传感器：实测 ${num(g, "rateHz", 0)} Hz，读数 x ${num(g, "x", 2)}、y ${num(g, "y", 2)}、z ${num(g, "z", 2)} m/s²\n")
        } ?: b.append("  重力传感器：没有读到\n")
        report.optJSONObject("gravityChecks")?.let { g ->
            for ((key, name) in listOf("upright" to "竖直立起", "flat" to "平放屏幕朝上")) {
                g.optJSONObject(key)?.let { b.append("  重力方向（$name）：${if (it.optBoolean("asExpected")) "与预期一致" else "与预期不一致"}\n") }
            }
        }
        report.optJSONObject("thermal")?.let { b.append("  热状态：探测前 ${it.opt("before")}，探测后 ${it.opt("after")}（0 为正常）\n") }
        d?.let { b.append("  电池温度 ${num(it, "batteryTempC", 1)} °C，剩余空间 ${it.opt("freeStorageMB")} MB，系统照片选择器${if (it.optBoolean("photoPicker")) "可用" else "不可用"}\n") }
        val errors = report.optJSONArray("errors")
        if (errors != null && errors.length() > 0) {
            b.append("出错的步骤\n")
            for (i in 0 until errors.length()) errors.getJSONObject(i).let { b.append("  ${it.opt("step")}：${it.opt("error")}\n") }
        }
        b.append("\n以上是本机一次探测的读数。延迟一项是系统的估计值，不是实测的出声时刻。")
        return b.toString()
    }

    /** 一次实拍的一行文字。 */
    private fun runLine(run: JSONObject?, framesKey: String): String {
        if (run == null) return "没有做"
        if (run.has("skipped")) return "跳过（${run.opt("skipped")}）"
        val f = run.optJSONObject(framesKey) ?: run.optJSONObject("frames")
        val b = StringBuilder()
        if (run.has("size")) b.append("${run.opt("size")}，")
        if (f == null || !f.has("measuredFps")) {
            b.append("没有收到足够的帧")
        } else {
            b.append("实测 ${num(f, "measuredFps", 2)} fps，间隔标准差 ${num(f, "jitterSdMs", 3)} ms，P95 ${num(f.optJSONObject("intervalMs"), "p95", 2)} ms，")
            b.append("到帧 ${num(f, "deliveredPercent", 1)}%，${if (f.optBoolean("pass")) "达标" else "不达标"}")
        }
        if (run.optBoolean("manualExposure")) {
            b.append("；设定曝光 ${ms(run, "requestedExposureMs")}，上报 ${ms(run, "exposureMsMedian")}")
        } else if (run.has("exposureMsMedian")) {
            b.append("；上报曝光 ${ms(run, "exposureMsMedian")}")
        }
        run.optJSONObject("arrivalLagMs")?.let { b.append("；画面到达延迟 P50 ${ms(it, "p50")}、P95 ${ms(it, "p95")}") }
        run.optJSONObject("copyMs")?.let { b.append("；单帧拷贝 P95 ${ms(it, "p95")}") }
        if (run.has("declaredSupported") && !run.isNull("declaredSupported")) b.append("；系统声明${if (run.optBoolean("declaredSupported")) "支持" else "不支持"}这组输出")
        if (run.has("error")) b.append("；出错 ${run.opt("error")}")
        if (run.has("sessionError")) b.append("；建立会话出错 ${run.opt("sessionError")}")
        return b.toString()
    }

    private fun yes(v: Boolean) = if (v) "是" else "否"

    private fun num(o: JSONObject?, key: String, digits: Int): String {
        val v = o?.optDouble(key, Double.NaN) ?: Double.NaN
        return if (v.isNaN()) "—" else String.format(Locale.US, "%.${digits}f", v)
    }

    private fun ms(o: JSONObject?, key: String): String = num(o, key, 2).let { if (it == "—") "未上报" else "$it ms" }

    private fun stamp(pattern: String, millis: Long): String = SimpleDateFormat(pattern, Locale.US).format(Date(millis))
}
