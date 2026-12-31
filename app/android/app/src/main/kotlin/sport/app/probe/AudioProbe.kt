package sport.app.probe

import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTimestamp
import android.media.AudioTrack
import org.json.JSONArray
import org.json.JSONObject
import sport.kernel.Stats
import kotlin.math.PI
import kotlin.math.max
import kotlin.math.sin

/** 音频输出：是否声明低延迟、低延迟音轨是否被接受、系统估计的输出延迟。会播放两声很轻的提示音。 */
internal class AudioProbe(private val context: Context) {
    private val manager = context.getSystemService(AudioManager::class.java)

    fun collect(): JSONObject {
        val o = JSONObject()
        val pm = context.packageManager
        o.put("featureLowLatency", pm.hasSystemFeature(PackageManager.FEATURE_AUDIO_LOW_LATENCY))
        o.put("featurePro", pm.hasSystemFeature(PackageManager.FEATURE_AUDIO_PRO))
        val rate = manager.getProperty(AudioManager.PROPERTY_OUTPUT_SAMPLE_RATE)?.toIntOrNull() ?: 48_000
        val burst = manager.getProperty(AudioManager.PROPERTY_OUTPUT_FRAMES_PER_BUFFER)?.toIntOrNull() ?: 256
        o.put("nativeSampleRate", rate).put("framesPerBuffer", burst)
        o.put("outputs", manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).map { "${it.type}:${it.productName}" }.toJson())
        o.put("mediaVolume", manager.getStreamVolume(AudioManager.STREAM_MUSIC)).put("mediaVolumeMax", manager.getStreamMaxVolume(AudioManager.STREAM_MUSIC))
        val runs = JSONArray()
        for ((name, usage) in listOf("navigationGuidance" to AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE, "media" to AudioAttributes.USAGE_MEDIA)) {
            runs.put(runCatching { play(name, usage, rate, burst) }.getOrElse { JSONObject().put("usage", name).put("error", it.toString()) })
        }
        o.put("tracks", runs)
        return o
    }

    /** 先播 0.5 秒静音让通路预热，再播 0.25 秒提示音。延迟按系统给出的输出时间戳推算。 */
    private fun play(name: String, usage: Int, rate: Int, burst: Int): JSONObject {
        val o = JSONObject().put("usage", name)
        val minBytes = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val track = AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder().setUsage(usage).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            .setAudioFormat(AudioFormat.Builder().setSampleRate(rate).setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
            .setBufferSizeInBytes(max(minBytes, burst * 2 * 2))
            .build()
        try {
            val granted = track.performanceMode == AudioTrack.PERFORMANCE_MODE_LOW_LATENCY
            o.put("lowLatencyGranted", granted)
            // 低延迟音轨被接受时，把缓冲收到两个硬件缓冲，这是正式播报打算用的大小。
            if (granted) runCatching { track.setBufferSizeInFrames(burst * 2) }
            o.put("bufferFrames", track.bufferSizeInFrames).put("bufferCapacityFrames", track.bufferCapacityInFrames)
            o.num("bufferMs", track.bufferSizeInFrames * 1000.0 / rate)
            val silence = ShortArray(burst)
            val tone = ShortArray(rate / 4) { i ->
                val t = i.toDouble() / rate
                val envelope = minOf(t / 0.01, (0.25 - t) / 0.02, 1.0).coerceAtLeast(0.0)
                (0.15 * envelope * sin(2 * PI * 1000 * t) * Short.MAX_VALUE).toInt().toShort()
            }
            track.play()
            val coldStart = System.nanoTime()
            var written = 0L
            val estimates = ArrayList<Double>()
            val stamp = AudioTimestamp()
            var coldMs: Double? = null
            while (written < rate / 2) {
                val n = track.write(silence, 0, silence.size)
                if (n <= 0) error("写入音轨失败，返回 $n")
                written += n
                if (coldMs == null && track.getTimestamp(stamp) && stamp.framePosition > 0) {
                    // 第 0 帧到达输出端的时刻，减去开始写入的时刻。
                    coldMs = (stamp.nanoTime - stamp.framePosition * 1e9 / rate - coldStart) / 1e6
                }
            }
            val toneFrame = written
            val toneStart = System.nanoTime()
            var offset = 0
            while (offset < tone.size) {
                val n = track.write(tone, offset, minOf(burst, tone.size - offset))
                if (n <= 0) break
                offset += n
                written += n
                if (track.getTimestamp(stamp) && stamp.framePosition > 0) {
                    estimates.add((stamp.nanoTime + (toneFrame - stamp.framePosition) * 1e9 / rate - toneStart) / 1e6)
                }
            }
            repeat(rate / 4 / burst) { track.write(silence, 0, silence.size) }
            o.num("coldStartMs", coldMs)
            o.num("warmLatencyMs", if (estimates.isEmpty()) null else Stats.median(estimates))
            o.put("timestampSamples", estimates.size)
            o.put("underruns", track.underrunCount)
        } finally {
            runCatching { track.stop() }
            track.release()
        }
        return o
    }
}
