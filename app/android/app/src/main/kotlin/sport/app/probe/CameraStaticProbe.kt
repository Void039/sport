package sport.app.probe

import android.graphics.ImageFormat
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.os.Build
import android.util.Size
import org.json.JSONArray
import org.json.JSONObject

/** 每个相机的静态特性。只读，不打开相机。 */
internal object CameraStaticProbe {
    private val capabilityNames = mapOf(
        0 to "BACKWARD_COMPATIBLE", 1 to "MANUAL_SENSOR", 2 to "MANUAL_POST_PROCESSING", 3 to "RAW", 4 to "PRIVATE_REPROCESSING",
        5 to "READ_SENSOR_SETTINGS", 6 to "BURST_CAPTURE", 7 to "YUV_REPROCESSING", 8 to "DEPTH_OUTPUT", 9 to "CONSTRAINED_HIGH_SPEED_VIDEO",
        10 to "MOTION_TRACKING", 11 to "LOGICAL_MULTI_CAMERA", 12 to "MONOCHROME", 13 to "SECURE_IMAGE_DATA", 14 to "SYSTEM_CAMERA",
        15 to "OFFLINE_PROCESSING", 16 to "ULTRA_HIGH_RESOLUTION_SENSOR", 17 to "REMOSAIC_REPROCESSING", 18 to "DYNAMIC_RANGE_TEN_BIT",
        19 to "STREAM_USE_CASE", 20 to "COLOR_SPACE_PROFILES",
    )
    private val levelNames = mapOf(0 to "LIMITED", 1 to "FULL", 2 to "LEGACY", 3 to "LEVEL_3", 4 to "EXTERNAL")

    fun collect(manager: CameraManager): JSONArray {
        val all = JSONArray()
        for (id in manager.cameraIdList) {
            val c = runCatching { manager.getCameraCharacteristics(id) }.getOrNull() ?: continue
            all.put(describe(id, c, null))
            for (physical in c.physicalCameraIds) {
                val p = runCatching { manager.getCameraCharacteristics(physical) }.getOrNull() ?: continue
                all.put(describe(physical, p, id))
            }
        }
        return all
    }

    /** 后置相机里用来做实拍的那一个：系统列出的第一个后置相机，通常是主摄所在的逻辑相机。 */
    fun mainBackCamera(manager: CameraManager): String? = manager.cameraIdList.firstOrNull {
        runCatching { manager.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING) }.getOrNull() == CameraMetadata.LENS_FACING_BACK
    }

    fun hasCapability(c: CameraCharacteristics, capability: Int): Boolean =
        c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES)?.contains(capability) == true

    private fun describe(id: String, c: CameraCharacteristics, parent: String?): JSONObject {
        val o = JSONObject().put("id", id).opt("logicalParent", parent)
        o.opt("facing", when (c.get(CameraCharacteristics.LENS_FACING)) { 0 -> "front"; 1 -> "back"; 2 -> "external"; else -> null })
        val level = c.get(CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL)
        o.opt("hardwareLevel", levelNames[level] ?: level?.toString())
        val capabilities = c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES)
        o.put("capabilities", (capabilities?.map { capabilityNames[it] ?: it.toString() } ?: emptyList()).toJson())
        o.opt("sensorOrientation", c.get(CameraCharacteristics.SENSOR_ORIENTATION))
        o.put("focalLengthsMm", (c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.map { round3(it.toDouble()) } ?: emptyList()).toJson())
        o.put("apertures", (c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_APERTURES)?.map { round3(it.toDouble()) } ?: emptyList()).toJson())
        o.opt("sensorSizeMm", c.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)?.let { "${round3(it.width.toDouble())}x${round3(it.height.toDouble())}" })
        o.opt("pixelArray", c.get(CameraCharacteristics.SENSOR_INFO_PIXEL_ARRAY_SIZE)?.text())
        o.opt("activeArray", c.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)?.let { "${it.width()}x${it.height()}" })
        o.opt("timestampSource", when (c.get(CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE)) { 0 -> "UNKNOWN"; 1 -> "REALTIME"; else -> null })
        val exposure = c.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)
        o.num("exposureMinMs", exposure?.lower?.let { it / 1e6 }).num("exposureMaxMs", exposure?.upper?.let { it / 1e6 })
        o.opt("isoRange", c.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE).text())
        o.num("maxFrameDurationMs", c.get(CameraCharacteristics.SENSOR_INFO_MAX_FRAME_DURATION)?.let { it / 1e6 })
        o.put("aeFpsRanges", (c.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)?.map { "${it.lower}–${it.upper}" } ?: emptyList()).toJson())
        o.put("aeModes", c.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_MODES).toJson())
        o.put("afModes", c.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES).toJson())
        o.opt("aeLockAvailable", c.get(CameraCharacteristics.CONTROL_AE_LOCK_AVAILABLE))
        o.opt("awbLockAvailable", c.get(CameraCharacteristics.CONTROL_AWB_LOCK_AVAILABLE))
        o.opt("aeCompensationRange", c.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE).text())
        o.put("videoStabilizationModes", c.get(CameraCharacteristics.CONTROL_AVAILABLE_VIDEO_STABILIZATION_MODES).toJson())
        o.put("opticalStabilizationModes", c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_OPTICAL_STABILIZATION).toJson())
        o.put("distortionCorrectionModes", c.get(CameraCharacteristics.DISTORTION_CORRECTION_AVAILABLE_MODES).toJson())
        o.put("noiseReductionModes", c.get(CameraCharacteristics.NOISE_REDUCTION_AVAILABLE_NOISE_REDUCTION_MODES).toJson())
        o.put("edgeModes", c.get(CameraCharacteristics.EDGE_AVAILABLE_EDGE_MODES).toJson())
        o.num("minFocusDistanceDiopters", c.get(CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE)?.toDouble())
        o.opt("focusCalibration", c.get(CameraCharacteristics.LENS_INFO_FOCUS_DISTANCE_CALIBRATION))
        if (Build.VERSION.SDK_INT >= 30) o.opt("zoomRatioRange", c.get(CameraCharacteristics.CONTROL_ZOOM_RATIO_RANGE).text())
        o.put("physicalIds", c.physicalCameraIds.toJson())

        val map = c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP) ?: return o
        // 逐帧画面（YUV）各尺寸能达到的最高帧率。只列宽度不小于 640 的。
        val yuv = JSONArray()
        for (size in (map.getOutputSizes(ImageFormat.YUV_420_888) ?: emptyArray<Size>()).filter { it.width >= 640 }.sortedByDescending { it.width * it.height }) {
            val ns = runCatching { map.getOutputMinFrameDuration(ImageFormat.YUV_420_888, size) }.getOrDefault(0L)
            yuv.put(JSONObject().put("size", size.text()).num("minFrameMs", ns / 1e6).num("maxFps", if (ns > 0) 1e9 / ns else null))
        }
        o.put("yuvSizes", yuv)
        val preview = JSONArray()
        for (size in (map.getOutputSizes(SurfaceTexture::class.java) ?: emptyArray<Size>()).filter { it.width in 1280..3840 }.sortedByDescending { it.width * it.height }) {
            val ns = runCatching { map.getOutputMinFrameDuration(SurfaceTexture::class.java, size) }.getOrDefault(0L)
            preview.put(JSONObject().put("size", size.text()).num("maxFps", if (ns > 0) 1e9 / ns else null))
        }
        o.put("privateSizes", preview)
        val high = JSONArray()
        for (size in map.highSpeedVideoSizes ?: emptyArray<Size>()) {
            val ranges = runCatching { map.getHighSpeedVideoFpsRangesFor(size) }.getOrNull() ?: continue
            high.put(JSONObject().put("size", size.text()).put("fpsRanges", ranges.map { "${it.lower}–${it.upper}" }.toJson()))
        }
        o.put("highSpeed", high)
        return o
    }
}
