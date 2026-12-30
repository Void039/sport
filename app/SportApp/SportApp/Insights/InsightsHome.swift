import SportKernel
import SwiftData
import SwiftUI

struct InsightsHome: View {
    @Environment(AppEnvironment.self) private var app
    @Query(filter: #Predicate<ExerciseRecord> { !$0.isTombstoned }, sort: \ExerciseRecord.sortIndex) private var exercises: [ExerciseRecord]
    @Query(filter: #Predicate<WorkoutSession> { !$0.isTombstoned }, sort: \WorkoutSession.startedAt, order: .reverse) private var sessions: [WorkoutSession]
    @Query(filter: #Predicate<AssessmentRecord> { !$0.isTombstoned }, sort: \AssessmentRecord.date, order: .reverse) private var assessments: [AssessmentRecord]
    @State private var filter = Filter.all

    enum Filter: Hashable { case all, exercise(String), jump(JumpProtocol) }

    /// 只列出练过的动作。
    private var usedIDs: Set<String> { Set(sessions.flatMap(\.orderedExercises).map(\.exerciseID)) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("筛选", selection: $filter) {
                        Text("全部").tag(Filter.all)
                        ForEach(exercises.filter { usedIDs.contains($0.exerciseID) }) { Text($0.name).tag(Filter.exercise($0.exerciseID)) }
                        ForEach(JumpProtocol.allCases, id: \.self) { Text($0.title).tag(Filter.jump($0)) }
                    }
                }
                switch filter {
                case .all:
                    if sessions.isEmpty && assessments.isEmpty { ContentUnavailableView("还没有记录", systemImage: "calendar", description: Text("完成一次训练或测评后会显示在这里")) }
                    ForEach(timeline) { item in
                        switch item.content {
                        case .session(let s): NavigationLink { SessionView(session: s) } label: { SessionRow(session: s) }
                        case .assessment(let a): AssessmentRow(record: a)
                        }
                    }
                case .exercise(let id): if let e = exercises.first(where: { $0.exerciseID == id }) { ExerciseHistory(exercise: e, sessions: sessions) }
                case .jump(let k): JumpHistory(kind: k, records: assessments.filter { $0.kind == k })
                }
                Section { AccuracyNote() }
            }
            .navigationTitle("分析")
            .toolbar { GlobalImportButton() }
        }
    }

    private struct Item: Identifiable {
        enum Content { case session(WorkoutSession), assessment(AssessmentRecord) }
        let id: UUID
        let date: Date
        let content: Content
    }
    private var timeline: [Item] {
        (sessions.map { Item(id: $0.id, date: $0.startedAt, content: .session($0)) } + assessments.map { Item(id: $0.id, date: $0.date, content: .assessment($0)) }).sorted { $0.date > $1.date }
    }
}

private struct ExerciseHistory: View {
    @Environment(AppEnvironment.self) private var app
    let exercise: ExerciseRecord
    let sessions: [WorkoutSession]

    var body: some View {
        let unit = app.store.profile.unit, r = app.store.records(exerciseKey: exercise.exerciseKey)
        Section("纪录") {
            LabeledContent("最高正式估值", value: r.bestEstimate.map { "\(Format.kilograms($0.value, unit)) · \(Format.day($0.date))" } ?? "暂无")
            LabeledContent("成功完成的最大负重", value: r.heaviestLoad.map { "\(Format.kilograms($0.value, unit)) · \(Format.day($0.date))" } ?? "暂无")
            NavigationLink("负荷速度曲线") { ProfileCurveScreen(exercise: exercise) }
        }
        if !r.fastestByLoad.isEmpty {
            Section("同重量最快 MPV") {
                ForEach(r.fastestByLoad.sorted { $0.key > $1.key }, id: \.key) { load, m in
                    LabeledContent(load.text(in: unit), value: "\(Format.speed(m.value)) m/s · \(Format.day(m.date))").monospacedDigit()
                }
            }
        }
        Section("历史") {
            ForEach(sessions.filter { s in s.orderedExercises.contains { $0.exerciseKey == exercise.exerciseKey } }) { s in
                NavigationLink { SessionView(session: s) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Format.day(s.startedAt)).font(.subheadline.weight(.semibold))
                        ForEach(s.orderedExercises.filter { $0.exerciseKey == exercise.exerciseKey }.flatMap(\.orderedSets)) { SetRow(set: $0, unit: unit) }
                    }
                }
            }
        }
    }
}

/// 测评只在相同跳箱高度、相同附加负荷之间比较。
private struct JumpHistory: View {
    let kind: JumpProtocol
    let records: [AssessmentRecord]

    private struct Condition: Hashable { let boxCm: Int; let loadG: Int }
    private var groups: [(key: Condition, items: [AssessmentRecord])] {
        Dictionary(grouping: records.filter { !$0.isDraft }) { r in
            let t = r.orderedTrials.compactMap(\.trial).first
            return Condition(boxCm: Int(((t?.boxHeight ?? 0) * 100).rounded()), loadG: t?.extraLoad.grams ?? 0)
        }
        .map { (key: $0.key, items: $0.value) }
        .sorted { ($0.key.boxCm, $0.key.loadG) < ($1.key.boxCm, $1.key.loadG) }
    }

    var body: some View {
        if groups.isEmpty { Text("还没有有效成绩").foregroundStyle(.secondary) }
        ForEach(groups, id: \.key) { g in
            // 并列时取最早的一次。
            let best = g.items.sorted { $0.date < $1.date }.max { ($0.primaryScore ?? 0) < ($1.primaryScore ?? 0) }
            Section(title(g.key)) {
                if let best { LabeledContent("纪录", value: "\(kind.score(best.primaryScore)) · \(Format.day(best.date))") }
                ForEach(g.items) { AssessmentRow(record: $0) }
            }
        }
    }
    private func title(_ c: Condition) -> String {
        var t: [String] = []
        if c.boxCm > 0 { t.append("跳箱 \(c.boxCm) cm") }
        t.append(c.loadG > 0 ? "附加 \(Load(grams: c.loadG).text(in: .kg))" : "自重")
        return t.joined(separator: " · ")
    }
}
