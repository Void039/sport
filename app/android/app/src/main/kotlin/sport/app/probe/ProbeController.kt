package sport.app.probe

import android.content.Context
import android.hardware.Sensor
import android.os.Handler
import android.os.Looper
import org.json.JSONObject
import kotlin.math.abs

/** 重力方向检查的两个姿势。安卓的约定：哪根轴朝上，哪根轴的读数约为 +9.81。 */
enum class Posture(val key: String, val title: String, val instruction: String, val axis: Int) {
    UPRIGHT("upright", "竖直立起", "把手机竖着立起来，充电口朝下，屏幕对着自己，拿稳后点按钮", 1),
    FLAT("flat", "平放屏幕朝上", "把手机平放在桌面上，屏幕朝上，然后点按钮", 2),
}

data class GravityCheck(val x: Double, val y: Double, val z: Double, val asExpected: Boolean)

data class ProbeUiState(
    val running: Boolean = false,
    val stepIndex: Int = 0,
    val stepTitle: String = "",
    val result: ProbeResult? = null,
    val error: String? = null,
    val gravity: Map<Posture, GravityCheck> = emptyMap(),
    val gravityBusy: Posture? = null,
    val gravityMissing: Boolean = false,
)

/**
 * 探测页的状态。探测在后台线程上做，状态只在主线程上改，界面通过 onChange 得到通知。
 * 整个应用只有一个，旋转屏幕或离开页面不会中断正在进行的探测。
 */
class ProbeController(context: Context) {
    private val app = context.applicationContext
    private val main = Handler(Looper.getMainLooper())

    var state = ProbeUiState(result = ProbeRunner.latestReport(app)?.let { ProbeResult.load(it) })
        private set
    var onChange: (() -> Unit)? = null

    private fun update(change: (ProbeUiState) -> ProbeUiState) {
        main.post {
            state = change(state)
            onChange?.invoke()
        }
    }

    /** 在主线程上调用。已经在跑时不重复开始。 */
    fun start() {
        if (state.running) return
        state = state.copy(running = true, stepIndex = 0, stepTitle = ProbeRunner.steps[0], error = null)
        onChange?.invoke()
        val checks = gravityJson(state.gravity)
        Thread({
            try {
                val result = ProbeRunner(app).run(checks) { index, title -> update { it.copy(stepIndex = index, stepTitle = title) } }
                update { it.copy(running = false, result = result) }
            } catch (e: Throwable) {
                update { it.copy(running = false, error = e.toString()) }
            }
        }, "probe").start()
    }

    /** 采 1 秒重力读数，判断朝上的那根轴是不是约 +9.81，另两根轴是不是接近 0。 */
    fun checkGravity(posture: Posture) {
        if (state.gravityBusy != null) return
        state = state.copy(gravityBusy = posture)
        onChange?.invoke()
        Thread({
            val sample = runCatching { SensorProbe(app).sample(Sensor.TYPE_GRAVITY, 1.0) }.getOrNull()
            update { s ->
                if (sample == null) s.copy(gravityBusy = null, gravityMissing = true)
                else {
                    val v = doubleArrayOf(sample.x, sample.y, sample.z)
                    val ok = v[posture.axis] > 8.5 && v.indices.filter { it != posture.axis }.all { abs(v[it]) < 4.0 }
                    s.copy(gravityBusy = null, gravityMissing = false, gravity = s.gravity + (posture to GravityCheck(sample.x, sample.y, sample.z, ok)))
                }
            }
        }, "probe-gravity").start()
    }

    private fun gravityJson(checks: Map<Posture, GravityCheck>): JSONObject? {
        if (checks.isEmpty()) return null
        val o = JSONObject()
        for ((posture, c) in checks) {
            o.put(posture.key, JSONObject().num("x", c.x).num("y", c.y).num("z", c.z).put("expectedAxis", "xyz"[posture.axis].toString()).put("asExpected", c.asExpected))
        }
        return o
    }
}
