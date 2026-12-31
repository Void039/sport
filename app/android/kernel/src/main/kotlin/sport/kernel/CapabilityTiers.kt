package sport.kernel

/**
 * 设备能力分档。判据与《安卓版补充设计》§2.3 的表格逐条对应。
 * 这里只做判断，输入由能力探测填写。
 */
enum class CameraTier(val code: String, val plan: String) {
    A("C-A", "全功能实时测速，录制 1080p 60 fps"),
    B("C-B", "全功能实时测速，录制标注 720p，位移噪声另测"),
    C("C-C", "可实时测速。快门只能读取，不能设定，超限时提示补光"),
    D("C-D", "本机不提供实时测速，改用系统相机拍 1080p 60 fps 后导入分析"),
}

enum class HighSpeedTier(val code: String, val plan: String) {
    H240("H-240", "应用内录制跳跃"),
    H120("H-120", "可以录，成绩标“试算”，不计入正式成绩和纪录"),
    H0("H-0", "只能导入系统相机的慢动作，且须先通过真实性校验"),
}

enum class AudioTier(val code: String, val plan: String) {
    LL("A-LL", "按延迟预算验证"),
    STD("A-STD", "照常验证，预计余量不足"),
}

/** 一个分辨率在 60 fps 下的探测事实。没做的实拍记为 false。 */
data class NormalModeFacts(
    /** 逐帧输出的最小帧周期，毫秒。设备没有列出这个尺寸时为 null。 */
    val minFrameMs: Double?,
    /** 自动曝光的 10 秒实拍是否达标。 */
    val autoRunPass: Boolean,
    /** 手动曝光的 10 秒实拍是否达标。 */
    val manualRunPass: Boolean,
    /** 手动曝光实拍中，上报曝光时间的中位数与设定值的相对偏差。没有上报时为 null。 */
    val manualExposureError: Double?,
)

data class CameraFacts(
    /** 自动曝光的帧率范围里是否有固定 60。 */
    val fixed60Listed: Boolean,
    /** 是否声明手动传感器能力。 */
    val manualSensor: Boolean,
    /** 曝光时间下限，毫秒。 */
    val exposureMinMs: Double?,
    val p1080: NormalModeFacts,
    val p720: NormalModeFacts,
)

data class HighSpeedFacts(
    /** 受限高速会话是否列出 720p 及以上的该帧率。 */
    val listed240: Boolean,
    /** 实拍的中位帧间隔，毫秒。没做或失败时为 null。 */
    val medianIntervalMs240: Double?,
    val listed120: Boolean,
    val medianIntervalMs120: Double?,
)

data class AudioFacts(val declaresLowLatency: Boolean, val lowLatencyTrackGranted: Boolean)

data class TierDecision<T>(val tier: T, val reasons: List<String>)

object CapabilityTiers {
    /** 最小帧周期的上限。60 fps 的周期是 16.67 ms，设计稿写作 16.7 ms。 */
    const val MAX_FRAME_MS_FOR_60 = 16.7
    const val MAX_EXPOSURE_FLOOR_MS = 1.0
    /** 手动曝光算作生效：上报值与设定值相差不超过 10%。工程设计值。 */
    const val MAX_MANUAL_EXPOSURE_ERROR = 0.10
    const val HIGH_SPEED_TOLERANCE = 0.02

    fun camera(f: CameraFacts): TierDecision<CameraTier> {
        val reasons = ArrayList<String>()
        fun sixty(name: String, m: NormalModeFacts): Boolean {
            val frameOk = m.minFrameMs != null && m.minFrameMs <= MAX_FRAME_MS_FOR_60
            if (m.minFrameMs == null) reasons.add("$name：设备没有列出这个逐帧输出尺寸")
            else if (!frameOk) reasons.add("$name：最小帧周期 ${fmt(m.minFrameMs)} ms，达不到 60 fps")
            if (frameOk && !f.fixed60Listed) reasons.add("$name：帧率范围里没有固定 60")
            if (frameOk && f.fixed60Listed && !m.autoRunPass) reasons.add("$name：60 fps 实拍不达标")
            return frameOk && f.fixed60Listed && m.autoRunPass
        }
        fun manual(name: String, m: NormalModeFacts): Boolean {
            if (!f.manualSensor) return false
            if (f.exposureMinMs == null || f.exposureMinMs > MAX_EXPOSURE_FLOOR_MS) return false
            if (!m.manualRunPass) {
                reasons.add("$name：手动曝光下实拍不达标")
                return false
            }
            if (m.manualExposureError == null) {
                reasons.add("$name：没有上报曝光时间，无法确认手动曝光生效")
                return false
            }
            if (m.manualExposureError > MAX_MANUAL_EXPOSURE_ERROR) {
                reasons.add("$name：手动曝光没有生效，上报值与设定值相差 ${fmt(m.manualExposureError * 100)}%")
                return false
            }
            return true
        }
        val ok1080 = sixty("1080p", f.p1080)
        val ok720 = sixty("720p", f.p720)
        if (!f.manualSensor) reasons.add("没有声明手动传感器能力")
        else if (f.exposureMinMs == null) reasons.add("没有给出曝光时间范围")
        else if (f.exposureMinMs > MAX_EXPOSURE_FLOOR_MS) reasons.add("曝光时间下限 ${fmt(f.exposureMinMs)} ms，高于 1 ms")
        val tier = when {
            ok1080 && manual("1080p", f.p1080) -> CameraTier.A
            ok720 && manual("720p", f.p720) -> CameraTier.B
            ok1080 || ok720 -> CameraTier.C
            else -> CameraTier.D
        }
        return TierDecision(tier, reasons)
    }

    fun highSpeed(f: HighSpeedFacts): TierDecision<HighSpeedTier> {
        val reasons = ArrayList<String>()
        fun onRate(fps: Int, listed: Boolean, median: Double?): Boolean {
            if (!listed) {
                reasons.add("受限高速会话没有列出 720p 及以上的 $fps fps")
                return false
            }
            if (median == null) {
                reasons.add("$fps fps 实拍没有得到结果")
                return false
            }
            val period = 1000.0 / fps
            val ok = kotlin.math.abs(median - period) <= HIGH_SPEED_TOLERANCE * period
            if (!ok) reasons.add("$fps fps 实拍的中位帧间隔是 ${fmt(median)} ms，不在 ${fmt(period)} ms 的 ±2% 内")
            return ok
        }
        val tier = when {
            onRate(240, f.listed240, f.medianIntervalMs240) -> HighSpeedTier.H240
            onRate(120, f.listed120, f.medianIntervalMs120) -> HighSpeedTier.H120
            else -> HighSpeedTier.H0
        }
        return TierDecision(tier, reasons)
    }

    fun audio(f: AudioFacts): TierDecision<AudioTier> {
        val reasons = ArrayList<String>()
        if (!f.declaresLowLatency) reasons.add("设备没有声明低延迟音频")
        if (!f.lowLatencyTrackGranted) reasons.add("低延迟音轨没有被系统接受")
        return TierDecision(if (f.declaresLowLatency && f.lowLatencyTrackGranted) AudioTier.LL else AudioTier.STD, reasons)
    }

    private fun fmt(v: Double): String = (Math.round(v * 100.0) / 100.0).toString()
}
