import SportKernel
import SwiftData
import SwiftUI

/// 每个页面右上角的“导入视频”。先选这段视频是什么，再选文件。
struct GlobalImportButton: View {
    @State private var isPresented = false
    var body: some View {
        Button("导入视频", systemImage: "plus") { isPresented = true }
            .fullScreenCover(isPresented: $isPresented) { ImportRouter() }
    }
}

private struct ImportRouter: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<ExerciseRecord> { !$0.isTombstoned }, sort: \ExerciseRecord.sortIndex) private var exercises: [ExerciseRecord]
    @State private var route: Route?

    private enum Route {
        case barbell(SessionCover)
        case jump(JumpTarget)
    }

    var body: some View {
        switch route {
        case .barbell(let c): SessionCoverView(cover: c) { next in if let next { route = .barbell(next) } else { dismiss() } }
        case .jump(let t): JumpTestScreen(target: t)
        case nil: chooser
        }
    }

    private var chooser: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(JumpProtocol.allCases, id: \.self) { k in
                        ImportVideoButton(onPicked: { route = .jump(JumpTarget(kind: k, record: nil, initial: $0)) }) { Label(k.title, systemImage: "figure.jumprope") }
                    }
                } header: { Text("跳跃") } footer: { Text("请选 240 fps 的慢动作原片。") }
                Section {
                    ForEach(exercises.filter { $0.tracking == .barbell }) { e in
                        ImportVideoButton(onPicked: { open(e, $0) }) { Label(e.name, systemImage: "figure.strengthtraining.traditional") }
                    }
                } header: { Text("杠铃") } footer: { Text("请选 60 fps 以上、手机固定不动、从侧面正对杠铃片拍摄的视频。结果会记入进行中的训练，没有则新建一次。") }
            }
            .navigationTitle("这是什么视频？")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }

    private func open(_ e: ExerciseRecord, _ picked: VideoImporter.Picked) {
        let store = app.store
        let session = ((try? app.container.mainContext.fetch(FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.startedAt, order: .reverse)]))) ?? [])
            .first { !$0.isTombstoned && $0.endedAt == nil } ?? store.startSession()
        let target = session.orderedExercises.first { $0.exerciseKey == e.exerciseKey } ?? store.add(e, to: session)
        route = .barbell(.analyze(target, picked))
    }
}
