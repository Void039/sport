package sport.app.support

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.widget.Toast
import androidx.core.content.FileProvider
import java.io.File

/** 把报告交到用户手里的三条路：复制文字、分享文件、另存到用户选的位置。都不经过网络。 */
object Sharing {
    fun copy(context: Context, label: String, text: String) {
        val clipboard = context.getSystemService(ClipboardManager::class.java)
        clipboard.setPrimaryClip(ClipData.newPlainText(label, text))
        // 安卓 13 起系统自己会显示“已复制”，再提示一次就重复了。
        if (Build.VERSION.SDK_INT < 33) Toast.makeText(context, "已复制", Toast.LENGTH_SHORT).show()
    }

    fun shareFile(context: Context, file: File) {
        val result = runCatching {
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", file)
            val send = Intent(Intent.ACTION_SEND).setType("application/json").putExtra(Intent.EXTRA_STREAM, uri)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            send.clipData = ClipData.newRawUri(file.name, uri)
            context.startActivity(Intent.createChooser(send, "分享报告文件"))
        }
        if (result.isFailure) Toast.makeText(context, "没能打开分享：${result.exceptionOrNull()?.message}", Toast.LENGTH_LONG).show()
    }

    /** 把文件内容写到用户在系统文件选择器里选的位置。 */
    fun saveTo(context: Context, target: Uri, file: File) {
        val result = runCatching {
            context.contentResolver.openOutputStream(target)?.use { out -> file.inputStream().use { it.copyTo(out) } }
                ?: error("打不开目标位置")
        }
        Toast.makeText(context, if (result.isSuccess) "已保存" else "保存失败：${result.exceptionOrNull()?.message}", Toast.LENGTH_LONG).show()
    }

    fun openAppSettings(context: Context) {
        runCatching {
            context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)))
        }
    }
}
