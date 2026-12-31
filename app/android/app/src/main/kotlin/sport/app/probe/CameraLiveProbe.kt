package sport.app.probe

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.ImageFormat
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraConstrainedHighSpeedCaptureSession
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureFailure
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.TotalCaptureResult
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.hardware.HardwareBuffer
import android.media.Image
import android.media.ImageReader
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Range
import android.util.Size
import android.view.Surface
import org.json.JSONObject
import sport.kernel.FrameIntervals
import sport.kernel.Stats
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 实拍探测：按计划使用的输出组合真的拍几秒，统计帧间隔、延迟和上报的曝光。
 * 相机回调都在同一个后台线程上，调用方所在的线程只负责等待。
 */
internal class CameraLiveProbe(context: Context) {
    private val manager = context.getSystemService(CameraManager::class.java)
    private val thread = HandlerThread("probe-camera").apply { start() }
    private val handler = Handler(thread.looper)
    private val executor = Executor { handler.post(it) }
    /** 画面单独在一个线程上接收，与正式录制时的分析线程相当，不和相机回调互相排队。 */
    private val imageThread = HandlerThread("probe-frames").apply { start() }
    private val imageHandler = Handler(imageThread.looper)

    fun close() {
        thread.quitSafely()
        imageThread.quitSafely()
    }

    /**
     * 普通会话：一路逐帧画面加一路预览，与正式录制的组合相同。
     * @param manual 为真时关闭自动曝光，固定曝光时间和帧周期。
     */
    fun runNormal(id: String, c: CameraCharacteristics, size: Size, fps: Int, manual: Boolean, exposureNs: Long, seconds: Double): JSONObject {
        val out = JSONObject().put("kind", "normal").put("camera", id).put("size", size.text()).put("fps", fps).put("manualExposure", manual)
        val listed = c.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)?.any { it.lower == fps && it.upper == fps } == true
        out.put("fixedFpsRangeListed", listed)
        val realtime = c.get(CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE) == CameraMetadata.SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME
        val device = open(id) ?: return out.put("error", "无法打开相机")
        val frames = ImageReader.newInstance(size.width, size.height, ImageFormat.YUV_420_888, 4)
        // 预览那一路按“供显卡采样”申请，与真正显示到屏幕上的用法相同。
        val preview = ImageReader.newInstance(1280, 720, ImageFormat.PRIVATE, 3, HardwareBuffer.USAGE_GPU_SAMPLED_IMAGE)
        val stats = FrameStats(copyPixels = true, realtime = realtime)
        try {
            frames.setOnImageAvailableListener({ reader ->
                val image = runCatching { reader.acquireNextImage() }.getOrNull()
                if (image != null) {
                    stats.onImage(image)
                    image.close()
                }
            }, imageHandler)
            preview.setOnImageAvailableListener({ reader -> runCatching { reader.acquireLatestImage() }.getOrNull()?.close() }, imageHandler)
            val surfaces = listOf(frames.surface, preview.surface)
            val session = createSession(device, SessionConfiguration.SESSION_REGULAR, surfaces, out)
                ?: return out.put("error", "无法建立会话")
            val request = device.createCaptureRequest(CameraDevice.TEMPLATE_RECORD)
            surfaces.forEach { request.addTarget(it) }
            request.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, Range(fps, fps))
            request.set(CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE, CameraMetadata.CONTROL_VIDEO_STABILIZATION_MODE_OFF)
            request.set(CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE, CameraMetadata.LENS_OPTICAL_STABILIZATION_MODE_OFF)
            if (manual) {
                val exposure = c.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)?.clamp(exposureNs) ?: exposureNs
                val iso = c.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE)?.clamp(800) ?: 800
                request.set(CaptureRequest.CONTROL_AE_MODE, CameraMetadata.CONTROL_AE_MODE_OFF)
                request.set(CaptureRequest.SENSOR_EXPOSURE_TIME, exposure)
                request.set(CaptureRequest.SENSOR_FRAME_DURATION, 1_000_000_000L / fps)
                request.set(CaptureRequest.SENSOR_SENSITIVITY, iso)
                out.num("requestedExposureMs", exposure / 1e6).put("requestedIso", iso)
            }
            session.setRepeatingRequest(request.build(), stats.callback, handler)
            Thread.sleep((seconds * 1000).toLong())
            runCatching { session.stopRepeating() }
            runCatching { session.close() }
        } catch (e: Exception) {
            out.put("error", e.toString())
        } finally {
            runCatching { device.close() }
            flush()
            frames.close()
            preview.close()
        }
        stats.writeTo(out, fps, stats.imageTimes)
        return out
    }

    /** 受限高速会话：画面直接送硬件编码器，按编码器输出的时间戳统计。 */
    fun runHighSpeed(id: String, size: Size, fps: Int, seconds: Double): JSONObject {
        val out = JSONObject().put("kind", "highSpeed").put("camera", id).put("size", size.text()).put("fps", fps)
        val choice = CodecProbe.pick(size.width, size.height, fps)
        val mime = choice?.second ?: "video/avc"
        out.opt("encoder", choice?.first).put("mime", mime).put("encoderDeclaresSupport", choice != null)
        val device = open(id) ?: return out.put("error", "无法打开相机")
        var codec: MediaCodec? = null
        var surface: Surface? = null
        val stats = FrameStats(copyPixels = false, realtime = false)
        val encoded = ArrayList<Long>()
        val stop = AtomicBoolean(false)
        var drain: Thread? = null
        try {
            val format = MediaFormat.createVideoFormat(mime, size.width, size.height)
            format.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            format.setInteger(MediaFormat.KEY_BIT_RATE, (size.width * size.height * fps * 0.07).toInt())
            format.setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            format.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            format.setInteger(MediaFormat.KEY_OPERATING_RATE, fps)
            format.setInteger(MediaFormat.KEY_PRIORITY, 0)
            val encoder = if (choice != null) MediaCodec.createByCodecName(choice.first) else MediaCodec.createEncoderByType(mime)
            codec = encoder
            encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            val input = encoder.createInputSurface()
            surface = input
            encoder.start()
            drain = Thread {
                val info = MediaCodec.BufferInfo()
                var idle = 0
                while (idle < 25) {
                    val index = runCatching { encoder.dequeueOutputBuffer(info, 20_000) }.getOrDefault(MediaCodec.INFO_TRY_AGAIN_LATER)
                    if (index >= 0) {
                        if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) synchronized(encoded) { encoded.add(info.presentationTimeUs * 1000) }
                        runCatching { encoder.releaseOutputBuffer(index, false) }
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                    } else if (stop.get()) idle++
                }
            }
            drain.start()
            val session = createSession(device, SessionConfiguration.SESSION_HIGH_SPEED, listOf(input), out) as? CameraConstrainedHighSpeedCaptureSession
            if (session == null) {
                out.put("error", "无法建立高速会话")
            } else {
                val request = device.createCaptureRequest(CameraDevice.TEMPLATE_RECORD)
                request.addTarget(input)
                request.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, Range(fps, fps))
                session.setRepeatingBurst(session.createHighSpeedRequestList(request.build()), stats.callback, handler)
                Thread.sleep((seconds * 1000).toLong())
                runCatching { session.stopRepeating() }
                runCatching { session.close() }
            }
            runCatching { encoder.signalEndOfInputStream() }
        } catch (e: Exception) {
            out.put("error", e.toString())
        } finally {
            runCatching { device.close() }
            flush()
            // 无论成功与否都让取数据的线程结束，再停编码器。
            stop.set(true)
            runCatching { drain?.join(3000) }
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            runCatching { surface?.release() }
        }
        // 相机逐帧上报的时间和编码器输出的时间各统计一份，二者应当一致。
        stats.writeTo(out, fps, stats.resultTimes)
        out.put("encoded", intervalSummary(synchronized(encoded) { ArrayList(encoded) }, fps))
        return out
    }

    @SuppressLint("MissingPermission")
    private fun open(id: String): CameraDevice? {
        val latch = CountDownLatch(1)
        val abandoned = AtomicBoolean(false)
        var device: CameraDevice? = null
        try {
            manager.openCamera(id, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    // 等待已经超时的话，这个相机没人用了，直接关掉。
                    if (abandoned.get()) camera.close() else device = camera
                    latch.countDown()
                }
                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    latch.countDown()
                }
                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    latch.countDown()
                }
            }, handler)
        } catch (e: Exception) {
            return null
        }
        if (!latch.await(5, TimeUnit.SECONDS)) abandoned.set(true)
        return device
    }

    private fun createSession(device: CameraDevice, type: Int, surfaces: List<Surface>, out: JSONObject): CameraCaptureSession? {
        val latch = CountDownLatch(1)
        var session: CameraCaptureSession? = null
        val config = SessionConfiguration(type, surfaces.map { OutputConfiguration(it) }, executor, object : CameraCaptureSession.StateCallback() {
            override fun onConfigured(s: CameraCaptureSession) {
                session = s
                latch.countDown()
            }
            override fun onConfigureFailed(s: CameraCaptureSession) {
                latch.countDown()
            }
        })
        // 系统声明这组输出是否受支持。查询本身不受支持时留空。
        if (Build.VERSION.SDK_INT >= 29) out.opt("declaredSupported", runCatching { device.isSessionConfigurationSupported(config) }.getOrNull())
        return try {
            device.createCaptureSession(config)
            latch.await(5, TimeUnit.SECONDS)
            session
        } catch (e: Exception) {
            out.put("sessionError", e.toString())
            null
        }
    }

    /** 等两个线程上已排队的回调全部执行完。 */
    private fun flush() {
        val latch = CountDownLatch(2)
        handler.post { latch.countDown() }
        imageHandler.post { latch.countDown() }
        latch.await(2, TimeUnit.SECONDS)
    }

    private fun <T : Comparable<T>> Range<T>.clamp(value: T): T = when {
        value < lower -> lower
        value > upper -> upper
        else -> value
    }

    /**
     * 逐帧记录。画面相关的几项只在收画面的线程上写，拍摄结果相关的只在相机线程上写，
     * 会话关闭并 flush 之后才读取。
     */
    private class FrameStats(private val copyPixels: Boolean, private val realtime: Boolean) {
        val imageTimes = ArrayList<Long>()
        val resultTimes = ArrayList<Long>()
        private val arrivalLagMs = ArrayList<Double>()
        private val copyMs = ArrayList<Double>()
        private val exposureMs = ArrayList<Double>()
        private val iso = ArrayList<Double>()
        private val frameDurationMs = ArrayList<Double>()
        private val skewMs = ArrayList<Double>()
        private val stabilization = HashSet<Int>()
        private val optical = HashSet<Int>()
        private val physical = HashSet<String>()
        private var failed = 0
        private var bufferLost = 0
        private var scratch = ByteArray(0)
        private var rowStride = 0

        val callback = object : CameraCaptureSession.CaptureCallback() {
            override fun onCaptureCompleted(session: CameraCaptureSession, request: CaptureRequest, result: TotalCaptureResult) {
                result.get(CaptureResult.SENSOR_TIMESTAMP)?.let { resultTimes.add(it) }
                result.get(CaptureResult.SENSOR_EXPOSURE_TIME)?.let { exposureMs.add(it / 1e6) }
                result.get(CaptureResult.SENSOR_SENSITIVITY)?.let { iso.add(it.toDouble()) }
                result.get(CaptureResult.SENSOR_FRAME_DURATION)?.let { frameDurationMs.add(it / 1e6) }
                result.get(CaptureResult.SENSOR_ROLLING_SHUTTER_SKEW)?.let { skewMs.add(it / 1e6) }
                result.get(CaptureResult.CONTROL_VIDEO_STABILIZATION_MODE)?.let { stabilization.add(it) }
                result.get(CaptureResult.LENS_OPTICAL_STABILIZATION_MODE)?.let { optical.add(it) }
                if (Build.VERSION.SDK_INT >= 29) result.get(CaptureResult.LOGICAL_MULTI_CAMERA_ACTIVE_PHYSICAL_ID)?.let { physical.add(it) }
            }
            override fun onCaptureFailed(session: CameraCaptureSession, request: CaptureRequest, failure: CaptureFailure) {
                failed++
            }
            override fun onCaptureBufferLost(session: CameraCaptureSession, request: CaptureRequest, target: Surface, frameNumber: Long) {
                bufferLost++
            }
        }

        fun onImage(image: Image) {
            // 时间戳与哪个时钟同源，就用哪个时钟算延迟。来源未知时按不计休眠的单调时钟算，结果只作参考。
            val now = if (realtime) SystemClock.elapsedRealtimeNanos() else System.nanoTime()
            imageTimes.add(image.timestamp)
            arrivalLagMs.add((now - image.timestamp) / 1e6)
            if (!copyPixels) return
            // 正式录制时每帧都要把亮度平面拷出来，这里量一下这一步要多久。
            val plane = image.planes[0]
            val buffer = plane.buffer
            val n = buffer.remaining()
            if (scratch.size < n) scratch = ByteArray(n)
            val start = System.nanoTime()
            buffer.get(scratch, 0, n)
            copyMs.add((System.nanoTime() - start) / 1e6)
            rowStride = plane.rowStride
        }

        fun writeTo(out: JSONObject, fps: Int, times: List<Long>) {
            out.put("frames", intervalSummary(times, fps))
            out.put("captureFailed", failed).put("bufferLost", bufferLost)
            // 只有时间戳来源为 REALTIME 时，下面的延迟才确定是“曝光起点到应用收到画面”。
            out.put("timestampRealtime", realtime)
            if (arrivalLagMs.isNotEmpty()) out.put("arrivalLagMs", summary(arrivalLagMs.drop(arrivalLagMs.size / 10)))
            if (copyMs.isNotEmpty()) out.put("copyMs", summary(copyMs)).put("rowStride", rowStride)
            if (exposureMs.isNotEmpty()) out.num("exposureMsMin", exposureMs.min()).num("exposureMsMedian", Stats.median(exposureMs)).num("exposureMsMax", exposureMs.max())
            out.put("exposureReported", exposureMs.isNotEmpty())
            if (iso.isNotEmpty()) out.num("isoMedian", Stats.median(iso))
            if (frameDurationMs.isNotEmpty()) out.num("frameDurationMsMedian", Stats.median(frameDurationMs))
            if (skewMs.isNotEmpty()) out.num("rollingShutterSkewMsMedian", Stats.median(skewMs))
            out.put("videoStabilizationReported", stabilization.sorted().toJson()).put("opticalStabilizationReported", optical.sorted().toJson())
            out.put("activePhysicalIds", physical.sorted().toJson())
        }
    }

    companion object {
        /** 一串纳秒时间戳的帧间隔统计，达标线见内核的 FrameIntervals。帧数太少时只给出帧数。 */
        fun intervalSummary(timesNs: List<Long>, fps: Int): JSONObject {
            val o = JSONObject().put("count", timesNs.size)
            val r = FrameIntervals.evaluate(timesNs, fps) ?: return o.put("pass", false)
            o.put("counted", r.counted).num("measuredFps", r.measuredFps)
            o.put("intervalMs", JSONObject().num("mean", r.meanMs).num("sd", r.sdMs).num("p50", r.medianMs).num("p95", r.p95Ms).num("max", r.maxMs))
            o.num("medianIntervalMs", r.medianMs).num("jitterSdMs", r.jitterSdMs)
            o.put("longIntervals", r.longIntervals).put("missingFrames", r.missingFrames).num("deliveredPercent", r.deliveredPercent)
            return o.put("onRate", r.onRate).put("pass", r.pass)
        }
    }
}
