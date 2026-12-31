package sport.app.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import sport.app.R
import sport.app.SportApplication
import sport.app.support.CrashRecorder
import sport.app.support.FrameMonitor
import sport.app.support.Sharing

/** 底部的四个页签。key 用在自动截图的启动参数里。 */
enum class Tab(val key: String, val title: String, val icon: Int) {
    TRAIN("train", "训练", R.drawable.ic_tab_train),
    ASSESS("assess", "测评", R.drawable.ic_tab_assess),
    ANALYZE("analyze", "分析", R.drawable.ic_tab_analyze),
    ME("me", "我的", R.drawable.ic_tab_me),
}

/** “我的”下面的各级页面。route 是从“我的”往下的路径，空串表示页签本身。 */
private val routeTitles = mapOf(
    "about" to "关于与隐私",
    "proto" to "原型实测",
    "proto/probe" to "设备能力探测",
    "proto/walk" to "界面走查",
    "proto/frames" to "界面流畅度",
    "proto/crash" to "崩溃记录",
)

/** 解析启动参数，例如 "me/proto/probe"。认不出来的一律回到训练页。 */
internal fun parseStartPage(page: String?): Pair<Int, String> {
    if (page.isNullOrBlank()) return 0 to ""
    val parts = page.trim('/').split('/')
    val tab = Tab.entries.firstOrNull { it.key == parts[0] } ?: return 0 to ""
    val route = parts.drop(1).joinToString("/")
    return if (tab == Tab.ME && route in routeTitles) tab.ordinal to route else tab.ordinal to ""
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AppRoot(app: SportApplication, startPage: String?) {
    val start = remember { parseStartPage(startPage) }
    var tabIndex by rememberSaveable { mutableStateOf(start.first) }
    var route by rememberSaveable { mutableStateOf(start.second) }
    val tab = Tab.entries[tabIndex]
    val inSubPage = tab == Tab.ME && route.isNotEmpty()
    val title = if (inSubPage) routeTitles[route] ?: tab.title else tab.title

    fun up() {
        route = route.substringBeforeLast('/', "")
    }

    // 返回：先逐级退出子页面，再回到训练页，最后才交给系统退出应用。
    BackHandler(enabled = inSubPage || tabIndex != 0) {
        if (inSubPage) up() else tabIndex = 0
    }
    SideEffect { FrameMonitor.setPage(title) }

    // 横屏时挖孔在左右两侧，整个界面一起让开。竖屏时挖孔在顶部，由标题栏让开。
    Box(modifier = Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.displayCutout.only(WindowInsetsSides.Horizontal))) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text(title) },
                    navigationIcon = {
                        if (inSubPage) {
                            IconButton(onClick = { up() }) {
                                Icon(painter = painterResource(R.drawable.ic_back), contentDescription = "返回")
                            }
                        }
                    },
                )
            },
            bottomBar = {
                if (!inSubPage) {
                    NavigationBar {
                        for (t in Tab.entries) {
                            NavigationBarItem(
                                selected = t == tab,
                                onClick = {
                                    tabIndex = t.ordinal
                                    route = ""
                                },
                                icon = { Icon(painter = painterResource(t.icon), contentDescription = null) },
                                label = { Text(t.title) },
                            )
                        }
                    }
                }
            },
        ) { padding ->
            // consumeWindowInsets：标题栏和页签栏已经让开的部分不再重复让，键盘弹出时才不会多出一截空白。
            Surface(modifier = Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding), color = MaterialTheme.colorScheme.background) {
                when (tab) {
                    Tab.TRAIN -> TrainTab()
                    Tab.ASSESS -> AssessTab()
                    Tab.ANALYZE -> AnalyzeTab()
                    Tab.ME -> when (route) {
                        "about" -> AboutScreen()
                        "proto" -> PrototypeScreen(open = { route = "proto/$it" })
                        "proto/probe" -> ProbeScreen(app.probe)
                        "proto/walk" -> WalkthroughScreen(app.walkthrough)
                        "proto/frames" -> FramesScreen(app.walkthrough)
                        "proto/crash" -> CrashScreen()
                        else -> MeTab(open = { route = it })
                    }
                }
            }
        }
    }

    CrashNotice()
}

/** 上次运行如果崩溃过，启动时提示一次。 */
@Composable
private fun CrashNotice() {
    val context = LocalContext.current
    var crash by remember { mutableStateOf(CrashRecorder.pending(context)) }
    val text = crash ?: return
    fun close() {
        CrashRecorder.acknowledge(context)
        crash = null
    }
    AlertDialog(
        onDismissRequest = { close() },
        title = { Text("上次运行时异常退出") },
        text = {
            Text(
                "下面是出错时的记录，只保存在本机。复制后发给开发者，可以帮助定位问题。之后还能在“我的 → 原型实测 → 崩溃记录”里再看。\n\n" + text.take(1500),
                modifier = Modifier.verticalScroll(rememberScrollState()),
                style = MaterialTheme.typography.bodySmall,
            )
        },
        confirmButton = {
            TextButton(onClick = {
                Sharing.copy(context, "崩溃记录", text)
                close()
            }) { Text("复制并关闭") }
        },
        dismissButton = { TextButton(onClick = { close() }) { Text("关闭") } },
    )
}
