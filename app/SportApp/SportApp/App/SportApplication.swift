import SwiftData
import SwiftUI

@main
struct SportApplication: App {
    @State private var environment: AppEnvironment?
    @State private var failure: String?

    var body: some Scene {
        WindowGroup {
            Group {
                if let environment {
                    RootView()
                        .environment(environment)
                        .modelContainer(environment.container)
                } else if let failure {
                    ContentUnavailableView("无法打开训练数据", systemImage: "externaldrive.badge.exclamationmark", description: Text("\(failure)\n数据文件没有被改动。请重启应用，仍不行时先备份手机再更新应用。"))
                } else {
                    ProgressView()
                }
            }
            .task { await launch() }
        }
    }

    private func launch() async {
        guard environment == nil else { return }
        do {
            let e = AppEnvironment(container: try StoreFactory.make())
            await e.launchStorage()
            environment = e
            await e.launchVoice()
        } catch { failure = error.localizedDescription }
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            TrainHome().tabItem { Label("训练", systemImage: "figure.strengthtraining.traditional") }
            LabHome().tabItem { Label("测评", systemImage: "figure.jumprope") }
            InsightsHome().tabItem { Label("分析", systemImage: "chart.xyaxis.line") }
            ProfileHome().tabItem { Label("我的", systemImage: "person.crop.circle") }
        }
    }
}
