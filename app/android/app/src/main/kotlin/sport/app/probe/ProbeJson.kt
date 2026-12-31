package sport.app.probe

import android.util.Range
import android.util.Size
import org.json.JSONArray
import org.json.JSONObject
import sport.kernel.Stats

/** 报告用 JSON 的小工具。org.json 不接受非有限的浮点数，这里统一换成空值。 */
internal fun JSONObject.num(key: String, value: Double?): JSONObject =
    put(key, if (value == null || !value.isFinite()) JSONObject.NULL else round3(value))

internal fun JSONObject.opt(key: String, value: Any?): JSONObject = put(key, value ?: JSONObject.NULL)

internal fun round3(v: Double): Double = Math.round(v * 1000.0) / 1000.0

internal fun Range<*>?.text(): String? = this?.let { "${it.lower}–${it.upper}" }

internal fun Size.text(): String = "${width}x$height"

internal fun IntArray?.toJson(): JSONArray = JSONArray().also { a -> this?.forEach { a.put(it) } }

internal fun <T> Iterable<T>.toJson(): JSONArray = JSONArray().also { a -> forEach { a.put(it) } }

/** 一组毫秒数的摘要：个数、均值、标准差、P50、P95、最大值。 */
internal fun summary(ms: List<Double>): JSONObject {
    val o = JSONObject().put("n", ms.size)
    if (ms.isEmpty()) return o
    return o.num("mean", Stats.mean(ms)).num("sd", Stats.populationSD(ms)).num("p50", Stats.percentile(ms, 0.5))
        .num("p95", Stats.percentile(ms, 0.95)).num("max", ms.max())
}
