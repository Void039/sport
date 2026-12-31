package sport.app.probe

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import org.json.JSONObject
import sport.kernel.Stats

/** 重力传感器：是否存在、实际速率、时间基准、各轴符号。 */
internal class SensorProbe(context: Context) {
    private val manager = context.getSystemService(SensorManager::class.java)

    data class Sample(val count: Int, val rateHz: Double, val x: Double, val y: Double, val z: Double, val intervalSdMs: Double, val clockOffsetMs: Double) {
        fun toJson(): JSONObject = JSONObject().put("count", count).num("rateHz", rateHz).num("x", x).num("y", y).num("z", z)
            .num("intervalSdMs", intervalSdMs).num("clockOffsetMs", clockOffsetMs)
    }

    fun describe(): JSONObject {
        val o = JSONObject()
        for ((key, type) in listOf("gravity" to Sensor.TYPE_GRAVITY, "accelerometer" to Sensor.TYPE_ACCELEROMETER, "gyroscope" to Sensor.TYPE_GYROSCOPE)) {
            val s = manager.getDefaultSensor(type)
            o.put(key, if (s == null) JSONObject.NULL else JSONObject().put("name", s.name).put("vendor", s.vendor)
                .num("maxRateHz", if (s.minDelay > 0) 1e6 / s.minDelay else null).num("resolution", s.resolution.toDouble()))
        }
        return o
    }

    /** 按 100 Hz 采样若干秒，返回平均读数。没有该传感器或一个样本都没收到时返回 null。 */
    fun sample(type: Int = Sensor.TYPE_GRAVITY, seconds: Double = 1.0): Sample? {
        val sensor = manager.getDefaultSensor(type) ?: return null
        val thread = HandlerThread("probe-sensor").apply { start() }
        val times = ArrayList<Long>()
        val offsets = ArrayList<Double>()
        val sum = DoubleArray(3)
        val listener = object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) {
                synchronized(times) {
                    times.add(event.timestamp)
                    offsets.add((SystemClock.elapsedRealtimeNanos() - event.timestamp) / 1e6)
                    for (i in 0..2) sum[i] += event.values[i].toDouble()
                }
            }
            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        }
        try {
            if (!manager.registerListener(listener, sensor, 10_000, Handler(thread.looper))) return null
            Thread.sleep((seconds * 1000).toLong())
        } finally {
            manager.unregisterListener(listener)
            thread.quitSafely()
        }
        synchronized(times) {
            val n = times.size
            if (n < 2) return null
            val intervals = (1 until n).map { (times[it] - times[it - 1]) / 1e6 }
            return Sample(n, (n - 1) / ((times[n - 1] - times[0]) / 1e9), sum[0] / n, sum[1] / n, sum[2] / n, Stats.populationSD(intervals), Stats.median(offsets))
        }
    }
}
