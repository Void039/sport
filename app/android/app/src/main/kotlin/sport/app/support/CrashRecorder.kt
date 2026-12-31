package sport.app.support

import android.content.Context
import android.os.Build
import java.io.File
import java.io.PrintWriter
import java.io.StringWriter
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 崩溃记录。测试时手机不连电脑，所以应用自己把出错的堆栈写进本机文件，下次启动时提示。
 * 只写本机文件，不上传。
 */
object CrashRecorder {
    private const val PENDING = "pending.txt"
    private const val SHOWN = "last-shown.txt"

    private fun dir(context: Context): File = File(context.filesDir, "crash").apply { mkdirs() }

    fun install(context: Context) {
        val app = context.applicationContext
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            // 记录本身不能再出错，否则会盖住原来的崩溃。
            runCatching { File(dir(app), PENDING).writeText(describe(app, thread, error)) }
            previous?.uncaughtException(thread, error)
        }
    }

    /** 还没给用户看过的崩溃记录。没有时返回 null。 */
    fun pending(context: Context): String? = read(File(dir(context), PENDING))

    /** 最近一次已经看过的崩溃记录。 */
    fun lastShown(context: Context): String? = read(File(dir(context), SHOWN))

    /** 用户看过之后调用：记录留作“最近一次”，不再在启动时提示。 */
    fun acknowledge(context: Context) {
        val pending = File(dir(context), PENDING)
        if (!pending.exists()) return
        runCatching {
            pending.copyTo(File(dir(context), SHOWN), overwrite = true)
            pending.delete()
        }
    }

    private fun read(file: File): String? = runCatching { if (file.exists()) file.readText().ifBlank { null } else null }.getOrNull()

    private fun describe(context: Context, thread: Thread, error: Throwable): String {
        val trace = StringWriter().also { error.printStackTrace(PrintWriter(it)) }.toString()
        val info = runCatching { context.packageManager.getPackageInfo(context.packageName, 0) }.getOrNull()
        return buildString {
            append("时间：${SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US).format(Date())}\n")
            append("构建：${info?.longVersionCode ?: "?"}（${info?.versionName ?: "?"}）\n")
            append("机型：${Build.MANUFACTURER} ${Build.MODEL} · Android ${Build.VERSION.RELEASE}（API ${Build.VERSION.SDK_INT}）\n")
            append("线程：${thread.name}\n\n")
            append(trace)
        }
    }
}
