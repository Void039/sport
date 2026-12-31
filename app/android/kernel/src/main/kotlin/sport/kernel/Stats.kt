package sport.kernel

import kotlin.math.ceil
import kotlin.math.sqrt

/** 基础统计。与 Swift 内核的 Stats 逐项对应。 */
object Stats {
    fun mean(x: List<Double>): Double = x.sum() / x.size

    fun populationSD(x: List<Double>): Double {
        val m = mean(x)
        return sqrt(x.sumOf { (it - m) * (it - m) } / x.size)
    }

    fun median(x: List<Double>): Double {
        val s = x.sorted()
        val n = s.size
        return if (n % 2 == 1) s[n / 2] else (s[n / 2 - 1] + s[n / 2]) / 2
    }

    /** 去除线性趋势后的标准差，自由度 n − 2。样本不足或时间全相同时返回 null。 */
    fun detrendedSD(t: List<Double>, y: List<Double>): Double? {
        if (t.size != y.size || t.size < 3) return null
        val mt = mean(t)
        val my = mean(y)
        val sxx = t.sumOf { (it - mt) * (it - mt) }
        if (sxx <= 0) return null
        var sxy = 0.0
        for (i in t.indices) sxy += (t[i] - mt) * (y[i] - my)
        val k = sxy / sxx
        var ss = 0.0
        for (i in t.indices) {
            val r = y[i] - my - k * (t[i] - mt)
            ss += r * r
        }
        return sqrt(ss / (t.size - 2))
    }

    /** 最近秩百分位数，p 取 0–1。空列表返回 null。 */
    fun percentile(x: List<Double>, p: Double): Double? {
        if (x.isEmpty()) return null
        val rank = ceil(p * x.size).toInt().coerceIn(1, x.size)
        return x.sorted()[rank - 1]
    }
}
