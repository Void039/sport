package sport.app

import android.app.Application
import sport.app.probe.ProbeController
import sport.app.support.CrashRecorder
import sport.app.support.WalkthroughStore

class SportApplication : Application() {
    val probe: ProbeController by lazy { ProbeController(this) }
    val walkthrough: WalkthroughStore by lazy { WalkthroughStore(this) }

    override fun onCreate() {
        super.onCreate()
        CrashRecorder.install(this)
    }
}
