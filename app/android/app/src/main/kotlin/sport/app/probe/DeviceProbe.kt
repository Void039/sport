package sport.app.probe

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.display.DisplayManager
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.os.StatFs
import android.os.ext.SdkExtensions
import android.system.Os
import android.system.OsConstants
import android.view.Display
import org.json.JSONObject

/** 机型、系统、屏幕、存储、发热。全部是只读查询。 */
internal object DeviceProbe {
    fun collect(context: Context): JSONObject {
        val o = JSONObject()
        o.put("manufacturer", Build.MANUFACTURER).put("brand", Build.BRAND).put("model", Build.MODEL).put("device", Build.DEVICE)
        o.put("product", Build.PRODUCT).put("hardware", Build.HARDWARE).put("board", Build.BOARD)
        o.put("socManufacturer", Build.SOC_MANUFACTURER).put("socModel", Build.SOC_MODEL)
        o.put("androidRelease", Build.VERSION.RELEASE).put("sdk", Build.VERSION.SDK_INT).put("securityPatch", Build.VERSION.SECURITY_PATCH)
        o.put("buildDisplay", Build.DISPLAY)
        o.opt("colorOS", property("ro.build.version.oplusrom")).opt("otaVersion", property("ro.build.version.ota"))
        o.put("abis", Build.SUPPORTED_ABIS.asIterable().toJson())
        o.put("pageSize", runCatching { Os.sysconf(OsConstants._SC_PAGESIZE) }.getOrDefault(-1L))

        val memory = ActivityManager.MemoryInfo()
        context.getSystemService(ActivityManager::class.java).getMemoryInfo(memory)
        o.put("totalMemoryMB", memory.totalMem / 1_048_576)
        o.put("freeStorageMB", runCatching { StatFs(context.filesDir.path).availableBytes / 1_048_576 }.getOrDefault(-1L))

        val display = context.getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY)
        if (display != null) {
            o.put("displayModes", display.supportedModes.map { "${it.physicalWidth}x${it.physicalHeight}@${Math.round(it.refreshRate)}" }.distinct().toJson())
            o.num("refreshRate", display.refreshRate.toDouble())
        }

        val power = context.getSystemService(PowerManager::class.java)
        o.put("thermalStatus", power.currentThermalStatus)
        o.num("thermalHeadroom10s", runCatching { power.getThermalHeadroom(10).toDouble() }.getOrNull())
        val battery = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        o.num("batteryTempC", battery?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE)?.takeIf { it != Int.MIN_VALUE }?.let { it / 10.0 })
        o.opt("batteryPercent", battery?.let { b ->
            val level = b.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = b.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
            if (level >= 0 && scale > 0) level * 100 / scale else null
        })

        // 系统照片选择器：安卓 13 起自带，更早的版本要看系统组件更新到了第几版。这里只是记录。
        o.put("photoPicker", Build.VERSION.SDK_INT >= 33 || runCatching { SdkExtensions.getExtensionVersion(Build.VERSION_CODES.R) >= 2 }.getOrDefault(false))
        return o
    }

    /** 读一个系统属性。读不到返回 null，不影响其余探测。 */
    private fun property(name: String): String? = runCatching {
        val process = Runtime.getRuntime().exec(arrayOf("getprop", name))
        process.inputStream.bufferedReader().use { it.readLine() }?.trim()?.ifEmpty { null }
    }.getOrNull()
}
