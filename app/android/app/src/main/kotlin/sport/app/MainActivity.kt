package sport.app

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import sport.app.support.FrameMonitor
import sport.app.ui.AppRoot
import sport.app.ui.SportTheme

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        // 自动截图时用来直接打开某一页，例如 "me/proto/probe"。平时没有这个参数，从训练页开始。
        val startPage = if (savedInstanceState == null) intent?.getStringExtra("page") else null
        setContent {
            SportTheme {
                AppRoot(application as SportApplication, startPage)
            }
        }
    }

    override fun onStart() {
        super.onStart()
        FrameMonitor.attach(this)
    }

    override fun onStop() {
        FrameMonitor.detach(this)
        super.onStop()
    }
}
