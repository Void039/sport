package sport.app.probe

import android.media.MediaCodecInfo
import android.media.MediaCodecList
import org.json.JSONArray
import org.json.JSONObject

/** 硬件视频编码器能否承担 1080p 60 fps 和 720p 240 fps。 */
internal object CodecProbe {
    private val cases = listOf(Triple(1920, 1080, 60), Triple(1280, 720, 60), Triple(1280, 720, 120), Triple(1280, 720, 240), Triple(1920, 1080, 120), Triple(1920, 1080, 240))

    fun encoders(): List<MediaCodecInfo> = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { it.isEncoder }

    fun collect(): JSONArray {
        val all = JSONArray()
        for (info in encoders()) {
            for (mime in listOf("video/hevc", "video/avc")) {
                if (info.supportedTypes.none { it.equals(mime, ignoreCase = true) }) continue
                val video = runCatching { info.getCapabilitiesForType(mime).videoCapabilities }.getOrNull() ?: continue
                val o = JSONObject().put("name", info.name).put("mime", mime).put("hardware", info.isHardwareAccelerated).put("vendor", info.isVendor)
                o.opt("widths", video.supportedWidths.text()).opt("heights", video.supportedHeights.text()).opt("bitrate", video.bitrateRange.text())
                val supported = JSONArray()
                for ((w, h, fps) in cases) if (supports(video, w, h, fps)) supported.put("${w}x$h@$fps")
                o.put("supported", supported)
                all.put(o)
            }
        }
        return all
    }

    /** 选一个声明支持该尺寸和帧率的硬件编码器，HEVC 优先。都不声明支持时返回 null。 */
    fun pick(width: Int, height: Int, fps: Int): Pair<String, String>? {
        for (mime in listOf("video/hevc", "video/avc")) {
            for (info in encoders().filter { it.isHardwareAccelerated }) {
                if (info.supportedTypes.none { it.equals(mime, ignoreCase = true) }) continue
                val video = runCatching { info.getCapabilitiesForType(mime).videoCapabilities }.getOrNull() ?: continue
                if (supports(video, width, height, fps)) return info.name to mime
            }
        }
        return null
    }

    private fun supports(video: MediaCodecInfo.VideoCapabilities, w: Int, h: Int, fps: Int): Boolean =
        runCatching { video.areSizeAndRateSupported(w, h, fps.toDouble()) }.getOrDefault(false)
}
