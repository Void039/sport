import SportKernel
import SwiftData
import SwiftUI

struct LabHome: View {
    @Query(filter: #Predicate<AssessmentRecord> { !$0.isTombstoned }, sort: \AssessmentRecord.date, order: .reverse) private var records: [AssessmentRecord]
    @Environment(\.modelContext) private var context
    @State private var testing: JumpTarget?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(JumpProtocol.allCases, id: \.self) { k in
                        Button { testing = JumpTarget(kind: k, record: nil) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(k.title).font(.headline)
                                Text(k.summary).font(.subheadline).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: { Text("跳跃") } footer: { Text("需要 240 fps 的画面。可以直接录，也可以导入手机拍的慢动作原片。") }
                Section("最近测评") {
                    if records.isEmpty { Text("还没有测评记录").foregroundStyle(.secondary) }
                    ForEach(records.prefix(20)) { r in
                        Button { testing = JumpTarget(kind: r.kind, record: r) } label: { AssessmentRow(record: r) }
                            .buttonStyle(.plain)
                            .swipeActions { Button("删除", role: .destructive) { r.isTombstoned = true; r.updatedAt = Date(); try? context.save() } }
                    }
                }
            }
            .navigationTitle("测评")
            .toolbar { GlobalImportButton() }
            .fullScreenCover(item: $testing) { JumpTestScreen(target: $0) }
        }
    }
}

struct JumpTarget: Identifiable {
    let id = UUID()
    let kind: JumpProtocol
    let record: AssessmentRecord?
    /// 从全局入口带进来的视频。
    var initial: VideoImporter.Picked?
}

extension JumpProtocol {
    var summary: String {
        switch self {
        case .cmj: "站立下蹲后立即起跳，测跳高和滞空时间"
        case .sj: "从 90° 蹲姿静止起跳，不做预蹲"
        case .dj: "从跳箱落下后立即起跳，测触地时间和 RSI"
        }
    }
    /// 每个事件要停在哪一帧。
    var steps: [(role: JumpRole, text: String)] {
        let two: [(JumpRole, String)] = [(.takeoff, "脚完全离开地面的第一帧"), (.landing, "脚重新碰到地面的第一帧")]
        return self == .dj ? [(.touchdown, "从跳箱落下，脚首次碰地的第一帧")] + two : two
    }
}

enum JumpRole: String, CaseIterable { case touchdown = "首次触地", takeoff = "离地", landing = "落地" }

struct AssessmentRow: View {
    let record: AssessmentRecord
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(record.kind.title)
                Text(Format.day(record.date)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(record.isDraft ? "草稿" : record.kind.score(record.primaryScore)).font(.headline).monospacedDigit()
                Text("\(record.validCount) 次有效").font(.caption).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}
