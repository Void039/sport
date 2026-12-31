package sport.app.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import sport.app.support.CrashRecorder
import sport.app.support.FrameMonitor
import sport.app.support.Sharing
import sport.app.support.WalkthroughStore

@Composable
fun PrototypeScreen(open: (String) -> Unit) {
    PageColumn {
        InfoCard("原型实测", "这里的工具用来验证这台手机和这个安装包，不是训练功能。每一项都能生成报告，复制或分享给开发者。")
        NavRow("设备能力探测", "V0：相机、高速拍摄、音频各属于哪一档，约 1.5 分钟") { open("probe") }
        NavRow("界面走查", "按表逐条操作，选通过或不通过并写备注") { open("walk") }
        NavRow("界面流畅度", "各页面的慢帧比例") { open("frames") }
        NavRow("崩溃记录", "查看最近一次异常退出的记录") { open("crash") }
    }
}

@Composable
fun FramesScreen(store: WalkthroughStore) {
    val context = LocalContext.current
    var text by remember { mutableStateOf(store.frameText()) }
    PageColumn {
        InfoCard("怎么看", "先把各个页面都打开、滑动几下，再回到这里点“刷新”。慢帧指绘制耗时超过两个刷新周期的帧，每个页面的上限是 1%。数字只在本次运行期间累计。")
        InfoCard("各页面") {
            Text(text, style = MaterialTheme.typography.bodyMedium)
        }
        PrimaryButton("刷新") { text = store.frameText() }
        SecondaryButton("复制") { Sharing.copy(context, "界面流畅度", text) }
        SecondaryButton("清零") {
            FrameMonitor.reset()
            text = store.frameText()
        }
    }
}

@Composable
fun CrashScreen() {
    val context = LocalContext.current
    val last = remember { CrashRecorder.pending(context) ?: CrashRecorder.lastShown(context) }
    PageColumn {
        InfoCard("说明", "测试时手机不连电脑，所以应用出错时会把出错位置写进本机文件，下次打开时提示。记录只保存在本机。")
        if (last == null) {
            InfoCard("最近一次记录", "没有记录。")
        } else {
            InfoCard("最近一次记录") {
                Text(last.take(4000), style = MaterialTheme.typography.bodySmall)
            }
            SecondaryButton("复制记录") { Sharing.copy(context, "崩溃记录", last) }
        }
        InfoCard("验证这个功能", "点下面的按钮会让应用立刻异常退出。重新打开应用，应当看到“上次运行时异常退出”的提示。")
        SecondaryButton("制造一次崩溃（测试用）") {
            throw IllegalStateException("测试用：在“崩溃记录”页手动制造的崩溃")
        }
    }
}
