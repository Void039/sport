import Foundation
import Observation
import SwiftData
import SwiftUI

/// 全应用共用的对象：数据库、播报器和录制写入队列。
@MainActor
@Observable
final class AppEnvironment {
    let container: ModelContainer
    @ObservationIgnored let announcer = Announcer()
    @ObservationIgnored let journal: RecordingJournal
    var isVoiceReady = false

    init(container: ModelContainer) {
        self.container = container
        journal = RecordingJournal(container: container)
    }

    var store: WorkoutStore { WorkoutStore(context: container.mainContext) }

    func launchStorage() async {
        PreferenceKey.register()
        store.seedIfNeeded()
        await MediaLibrary.recover(in: container.mainContext)
        recoverInterruptedRecordings()
    }

    /// 提示音首次生成要几秒，不挡住界面。
    func launchVoice() async {
        let container = container
        announcer.onTiming = { t in
            Task { @MainActor in
                let x = LocalAudioTrace(route: t.route)
                x.requestToActiveMs = t.requestToActive
                x.requestToRenderMs = t.requestToRender
                x.note = t.note
                container.mainContext.insert(x)
            }
        }
        if Platform.canCapture {
            await announcer.prepare()
            isVoiceReady = announcer.clips.isComplete
        }
    }

    /// 上次录到一半被系统结束的组，保留已落盘的动作，转入待复核。
    private func recoverInterruptedRecordings() {
        let context = container.mainContext
        for r in (try? context.fetch(FetchDescriptor<SetRecording>())) ?? [] where r.state == .recording || r.state == .finalizing || r.state == .draft {
            r.state = .reviewPending
            r.failureNote = "上次录制没有正常结束，已保留落盘的部分"
            if let last = (r.chunks ?? []).max(by: { $0.sequence < $1.sequence }), r.sourceTimescale > 0 { r.durationS = Double(last.endTick) / Double(r.sourceTimescale) }
        }
        try? context.save()
    }
}
