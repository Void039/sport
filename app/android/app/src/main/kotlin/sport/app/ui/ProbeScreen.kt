package sport.app.ui

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import sport.app.probe.Posture
import sport.app.probe.ProbeController
import sport.app.probe.ProbeRunner
import sport.app.support.Sharing
import java.util.Locale

@Composable
fun ProbeScreen(controller: ProbeController) {
    val context = LocalContext.current
    var state by remember { mutableStateOf(controller.state) }
    DisposableEffect(controller) {
        controller.onChange = { state = controller.state }
        state = controller.state
        onDispose { controller.onChange = null }
    }

    // 探测期间保持屏幕常亮：息屏后系统会收回相机，实拍就断了。
    val view = LocalView.current
    DisposableEffect(state.running) {
        view.keepScreenOn = state.running
        onDispose { view.keepScreenOn = false }
    }

    var denied by remember { mutableStateOf(false) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        denied = !granted
        if (granted) controller.start()
    }
    val saveAs = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri ->
        val file = state.result?.file
        if (uri != null && file != null) Sharing.saveTo(context, uri, file)
    }

    PageColumn {
        InfoCard(
            "这一步做什么",
            "读取这台手机的相机、编码器、传感器和音频能力，再用后置相机实拍几段，判断它属于哪一档。约 1.5 分钟，不需要杠铃。",
        ) {
            Text("实拍的画面只用来统计帧间隔，不保存。过程中会响两声很轻的提示音。", style = MaterialTheme.typography.bodyMedium)
            Text("开始前把手机放稳，后置镜头对着有光的地方，中途不要切到别的应用。", style = MaterialTheme.typography.bodyMedium)
        }

        InfoCard("重力方向检查（建议先做）", "两种姿势各点一次，每次约 1 秒。结果会写进随后的探测报告。") {
            for (posture in Posture.entries) {
                Text(posture.instruction, style = MaterialTheme.typography.bodyMedium)
                val check = state.gravity[posture]
                if (check != null) {
                    val reading = String.format(Locale.US, "x %.2f，y %.2f，z %.2f m/s²", check.x, check.y, check.z)
                    Text(
                        "${posture.title}：$reading，${if (check.asExpected) "与预期一致" else "与预期不一致"}",
                        style = MaterialTheme.typography.bodyMedium,
                        color = if (check.asExpected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.error,
                    )
                }
                SecondaryButton(
                    text = if (state.gravityBusy == posture) "正在读取…" else "检查：${posture.title}",
                    enabled = state.gravityBusy == null && !state.running,
                ) { controller.checkGravity(posture) }
            }
            if (state.gravityMissing) {
                Text("没有读到重力传感器。", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.error)
            }
        }

        if (state.running) {
            InfoCard("正在探测") {
                val total = ProbeRunner.steps.size
                Text(
                    "第 ${state.stepIndex + 1}/$total 步：${state.stepTitle}",
                    style = MaterialTheme.typography.bodyLarge,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                )
                LinearProgressIndicator(progress = { (state.stepIndex + 1).toFloat() / total }, modifier = Modifier.fillMaxWidth())
                Text("屏幕会保持常亮。请不要离开这一页。", style = MaterialTheme.typography.bodyMedium)
            }
        } else {
            PrimaryButton(if (state.result == null) "开始探测" else "重新探测") {
                if (context.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) controller.start()
                else permission.launch(Manifest.permission.CAMERA)
            }
        }

        if (denied && !state.running) {
            InfoCard("没有相机权限", "实拍需要相机权限。没有权限也可以探测，但只能得到音频档位，相机和高速档位无法判定。") {
                SecondaryButton("再次申请相机权限") { permission.launch(Manifest.permission.CAMERA) }
                SecondaryButton("去系统设置里打开") { Sharing.openAppSettings(context) }
                SecondaryButton("不用相机，只做其余项目") {
                    denied = false
                    controller.start()
                }
            }
        }

        state.error?.let { InfoCard("探测没有完成", "出错：$it") }

        state.result?.let { result ->
            InfoCard("档位") {
                Text("相机：${result.cameraTier ?: "未判定"}", style = MaterialTheme.typography.titleMedium)
                Text("高速：${result.highSpeedTier ?: "未判定"}", style = MaterialTheme.typography.titleMedium)
                Text("音频：${result.audioTier}", style = MaterialTheme.typography.titleMedium)
            }
            InfoCard("摘要") {
                Text(result.summary, style = MaterialTheme.typography.bodySmall)
            }
            PrimaryButton("分享报告文件") { Sharing.shareFile(context, result.file) }
            SecondaryButton("复制摘要") { Sharing.copy(context, "设备能力探测", result.summary) }
            SecondaryButton("另存为…") { saveAs.launch(result.file.name) }
        }
    }
}
