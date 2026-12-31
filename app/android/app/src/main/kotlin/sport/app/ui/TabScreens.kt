package sport.app.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext

// 第 1 包只有外壳和能力探测。下面三个页签如实写明现在没有什么、哪一包提供，不放做不了事的假按钮。

@Composable
fun TrainTab() {
    PageColumn {
        InfoCard("训练", "这一版还不能记录训练。")
        InfoCard("第 2 包提供", "训练日志：选动作、记重量和次数、组间计时。动作库和身体参数。演示模式，用合成的杠铃画面走一遍录制流程。")
        InfoCard("第 3 包提供", "用相机录制杠铃动作，实时测速和语音播报，录完后回放、纠错和裁剪。能做到哪一步，取决于本机的相机档位。")
        InfoCard("现在可以做", "到“我的 → 原型实测”做设备能力探测和界面走查。")
    }
}

@Composable
fun AssessTab() {
    PageColumn {
        InfoCard("测评", "这一版还不能做测评。")
        InfoCard("第 4 包提供", "纵跳测评：录制或导入慢动作视频，逐帧标记起跳和落地，按腾空时间估算高度。导入的慢动作要先通过真实性校验。")
        InfoCard("现在可以做", "设备能力探测会给出本机的高速档位，它决定跳跃能不能在应用内录制。")
    }
}

@Composable
fun AnalyzeTab() {
    PageColumn {
        InfoCard("分析", "这一版还没有历史数据可看。")
        InfoCard("第 2 包提供", "训练历史、负荷速度曲线、个人纪录和数据导出。")
    }
}

@Composable
fun MeTab(open: (String) -> Unit) {
    PageColumn {
        NavRow("原型实测", "设备能力探测、界面走查、界面流畅度、崩溃记录") { open("proto") }
        NavRow("关于与隐私", "版本、权限和数据存放位置") { open("about") }
    }
}

@Composable
fun AboutScreen() {
    val context = LocalContext.current
    val version = remember {
        runCatching { context.packageManager.getPackageInfo(context.packageName, 0) }.getOrNull()
            ?.let { "构建 ${it.longVersionCode}（${it.versionName}）" } ?: "未知"
    }
    PageColumn {
        InfoCard("版本", version) {
            Text("这是测试签名的安装包，只用于在自己的手机上验证，不是正式发布的版本。", style = MaterialTheme.typography.bodyMedium)
        }
        InfoCard("联网", "本应用没有联网权限，任何数据都不会离开这台手机，除非你自己点“分享”或“另存为”。")
        InfoCard("权限", "只会申请相机权限，在第一次需要用相机时才申请。拒绝后其余功能照常可用。不申请麦克风、存储和定位权限。")
        InfoCard("数据", "探测报告、走查结果和崩溃记录都存在应用自己的私有目录里，不参与系统备份。卸载应用会一并删除。")
    }
}
