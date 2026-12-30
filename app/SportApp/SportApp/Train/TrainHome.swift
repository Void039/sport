import SportKernel
import SwiftData
import SwiftUI

struct TrainHome: View {
    @Environment(AppEnvironment.self) private var app
    @Query(filter: #Predicate<WorkoutSession> { !$0.isTombstoned }, sort: \WorkoutSession.startedAt, order: .reverse) private var sessions: [WorkoutSession]
    @State private var path = NavigationPath()

    private var active: WorkoutSession? { sessions.first { $0.endedAt == nil } }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    if let active {
                        NavigationLink(value: active) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("继续训练").font(.headline)
                                Text("\(active.startedAt.formatted(date: .omitted, time: .shortened)) 开始 · \(active.orderedExercises.count) 个动作").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Button {
                            path.append(app.store.startSession())
                        } label: { Label("开始训练", systemImage: "play.fill").font(.headline) }
                    }
                    NavigationLink { ExerciseLibrary() } label: { Label("动作库", systemImage: "books.vertical") }
                }
                Section("最近训练") {
                    let done = sessions.filter { $0.endedAt != nil }.prefix(20)
                    if done.isEmpty { Text("还没有训练记录").foregroundStyle(.secondary) }
                    ForEach(Array(done)) { s in NavigationLink(value: s) { SessionRow(session: s) } }
                }
            }
            .navigationTitle("训练")
            .toolbar { GlobalImportButton() }
            .navigationDestination(for: WorkoutSession.self) { SessionView(session: $0) }
        }
    }
}

struct SessionRow: View {
    let session: WorkoutSession
    var body: some View {
        let names = session.orderedExercises.map(\.nameSnapshot), pending = session.orderedExercises.flatMap(\.orderedSets).filter { !$0.isConfirmed }.count
        VStack(alignment: .leading, spacing: 4) {
            Text(Format.day(session.startedAt)).font(.headline)
            Text(names.isEmpty ? "没有动作" : names.joined(separator: "、")).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            if pending > 0 { Text("\(pending) 组待复核").font(.caption).foregroundStyle(.orange) }
        }
    }
}

struct SessionView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Bindable var session: WorkoutSession
    @State private var picksExercise = false
    @State private var logging: WorkoutExercise?
    @State private var editing: WorkoutSet?
    @State private var cover: SessionCover?
    @State private var asksEnd = false
    @State private var asksDelete = false

    private var unit: WeightUnit { app.store.profile.unit }

    var body: some View {
        List {
            if let deadline = restDeadline { Section { RestTimer(deadline: deadline) { clearRest() } } }
            ForEach(session.orderedExercises) { e in
                Section {
                    ForEach(e.orderedSets) { s in
                        Button { open(s) } label: { SetRow(set: s, unit: unit) }
                            .buttonStyle(.plain)
                            .swipeActions {
                                Button("删除", role: .destructive) { app.store.remove(s) }
                                Button("编辑") { editing = s }
                            }
                    }
                    actions(e)
                } header: { header(e) }
            }
            Section {
                Button("添加动作", systemImage: "plus") { picksExercise = true }
                TextField("训练备注", text: $session.notes, axis: .vertical)
            }
            if session.endedAt == nil {
                Section { Button("结束训练", systemImage: "checkmark.circle") { asksEnd = true } }
            } else {
                Section { Button("删除这次训练", role: .destructive) { asksDelete = true } }
            }
            Section { AccuracyNote() }
        }
        .navigationTitle(session.endedAt == nil ? "本次训练" : Format.day(session.startedAt))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $picksExercise) { ExercisePicker { _ = app.store.add($0, to: session) } }
        .sheet(item: $logging) { e in SetLogSheet(exercise: e, set: nil, unit: unit) }
        .sheet(item: $editing) { s in if let e = s.exercise { SetLogSheet(exercise: e, set: s, unit: unit) } }
        // 只用一个全屏入口：录完直接换成复核页，不会出现前一页还没收起、后一页弹不出来。
        .fullScreenCover(item: $cover) { c in SessionCoverView(cover: c) { cover = $0 } }
        .confirmationDialog("结束这次训练？", isPresented: $asksEnd, titleVisibility: .visible) {
            Button("结束") { session.endedAt = Date(); session.updatedAt = Date(); try? app.container.mainContext.save(); dismiss() }
        } message: { Text(pendingCount > 0 ? "还有 \(pendingCount) 组录制没有复核，之后仍可继续。" : "之后仍可补记和修改。") }
        .confirmationDialog("删除这次训练？", isPresented: $asksDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) { session.isTombstoned = true; try? app.container.mainContext.save(); dismiss() }
        } message: { Text("其中的组不再计入曲线和纪录。视频要到“我的 → 视频空间”里清理。") }
        .onDisappear { try? app.container.mainContext.save() }
    }

    private var pendingCount: Int { session.orderedExercises.flatMap(\.orderedSets).filter { !$0.isConfirmed }.count }
    private var restDeadline: Date? {
        guard session.endedAt == nil else { return nil }
        return session.orderedExercises.flatMap(\.orderedSets).compactMap(\.restDeadline).max().flatMap { $0 > Date() ? $0 : nil }
    }
    private func clearRest() { for s in session.orderedExercises.flatMap(\.orderedSets) { s.restDeadline = nil } }

    private func open(_ s: WorkoutSet) {
        if let r = s.recording { cover = .review(r.id) } else { editing = s }
    }

    private func header(_ e: WorkoutExercise) -> some View {
        HStack {
            Text(e.nameSnapshot).font(.headline).foregroundStyle(.primary)
            Text(e.order.title).font(.caption)
            Spacer()
            if e.orderedSets.isEmpty {
                Button("移除", systemImage: "minus.circle") { e.isTombstoned = true }.labelStyle(.iconOnly).font(.body)
            }
        }
        .textCase(nil)
    }

    private func actions(_ e: WorkoutExercise) -> some View {
        HStack(spacing: 12) {
            Button("记一组", systemImage: "square.and.pencil") { logging = e }
            if e.tracking == .barbell {
                Button("录制", systemImage: "video.fill") { cover = .record(e) }.disabled(!Platform.canCapture)
                ImportVideoButton(onPicked: { cover = .analyze(e, $0) }) { Label("导入", systemImage: "square.and.arrow.down") }
            }
        }
        .buttonStyle(.bordered)
        .font(.subheadline)
    }
}

enum SessionCover: Identifiable {
    case record(WorkoutExercise)
    case analyze(WorkoutExercise, VideoImporter.Picked)
    case review(UUID)
    var id: String {
        switch self {
        case .record(let e): "record-\(e.id)"
        case .analyze(_, let p): "analyze-\(p.fileName)"
        case .review(let id): "review-\(id)"
        }
    }
}

struct SessionCoverView: View {
    let cover: SessionCover
    let onChange: (SessionCover?) -> Void
    var body: some View {
        switch cover {
        case .record(let e): RecordFlow(exercise: e) { onChange($0.map { .review($0) }) }
        case .analyze(let e, let p): NavigationStack { OfflineSetupScreen(exercise: e, picked: p) { onChange($0.map { .review($0) }) } }
        case .review(let id): NavigationStack { ReviewScreen(recordingID: id) }
        }
    }
}

struct SetRow: View {
    let set: WorkoutSet
    let unit: WeightUnit
    var body: some View {
        let s = set.summary, best = set.velocityMetric == .mpv ? s.bestMPV : s.bestMCV
        HStack(alignment: .firstTextBaseline) {
            Text("\(set.load.text(in: unit)) × \(s.countedReps)").font(.body.weight(.medium)).monospacedDigit()
            if set.isWarmup { tag("热身", .blue) }
            if !set.isSuccessful { tag("未完成", .red) }
            if set.isEngineeringOnly { tag("工程对照", .purple) }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if let best { Text("最快 \(Format.speed(best)) \(set.velocityMetricRaw)").monospacedDigit() }
                if let v = s.lastVelocityLoss { Text("衰减 \(Format.percent(v))").foregroundStyle(.secondary) }
                if !set.isConfirmed { Text("待复核").foregroundStyle(.orange) }
            }
            .font(.caption)
        }
        .contentShape(Rectangle())
    }
    private func tag(_ s: String, _ c: Color) -> some View {
        Text(s).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2).background(c.opacity(0.15), in: Capsule()).foregroundStyle(c)
    }
}

struct RestTimer: View {
    let deadline: Date
    let onSkip: () -> Void
    var body: some View {
        HStack {
            Label("组间休息", systemImage: "timer")
            Spacer()
            Text(timerInterval: Date()...max(deadline, Date()), countsDown: true).font(.title2.weight(.semibold)).monospacedDigit().frame(maxWidth: 90, alignment: .trailing)
            Button("跳过", action: onSkip).buttonStyle(.bordered)
        }
    }
}

/// 手动记录或修改一组。
struct SetLogSheet: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PreferenceKey.restSeconds) private var restSeconds = 150
    let exercise: WorkoutExercise
    let set: WorkoutSet?
    let unit: WeightUnit

    @State private var weight: Double?
    @State private var reps = 5
    @State private var isWarmup = false
    @State private var isMaximal = false
    @State private var isSuccessful = true
    @State private var includeInLVP = true
    @State private var rpe: Double?
    @State private var rir: Int?
    @State private var startsRest = true

    private var hasVelocity: Bool { self.set?.recording != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NumberField(title: "重量", unit: unit.rawValue, value: $weight)
                    if !hasVelocity { Stepper("次数 \(reps)", value: $reps, in: 0...100) }
                } footer: { if hasVelocity { Text("次数来自录制，请在回放里增删。只改重量不会改变已测的速度。") } }
                Section {
                    Toggle("热身组", isOn: $isWarmup)
                    if isWarmup { Toggle("全力向心", isOn: $isMaximal) }
                    Toggle("成功完成", isOn: $isSuccessful)
                    if hasVelocity { Toggle("纳入负荷速度曲线", isOn: $includeInLVP) }
                } footer: { if isWarmup { Text("热身组只有全力向心时，速度才能用于负荷速度曲线。") } }
                Section {
                    Picker("RPE", selection: $rpe) {
                        Text("未填写").tag(Double?.none)
                        ForEach(Array(stride(from: 5.0, through: 10, by: 0.5)), id: \.self) { Text(NumberField.format($0)).tag(Double?.some($0)) }
                    }
                    Picker("剩余次数 RIR", selection: $rir) {
                        Text("未填写").tag(Int?.none)
                        ForEach(0...6, id: \.self) { Text("\($0)").tag(Int?.some($0)) }
                    }
                }
                if set == nil { Section { Toggle("保存后开始休息 \(Format.clock(Double(restSeconds)))", isOn: $startsRest) } }
            }
            .navigationTitle(set == nil ? "记一组 \(exercise.nameSnapshot)" : "编辑这组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(weight == nil || weight! < 0) }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        let source = set ?? exercise.orderedSets.last
        weight = source.map { $0.load.value(in: unit) }
        if let source { reps = source.summary.countedReps }
        guard let set else { return }
        isWarmup = set.isWarmup
        isMaximal = set.isMaximalIntent
        isSuccessful = set.isSuccessful
        includeInLVP = set.includeInLVP
        rpe = set.rpe
        rir = set.rir
    }

    private func save() {
        guard let weight else { return }
        let load = Load(weight, unit), store = app.store
        let target = set ?? store.newSet(in: exercise, load: load)
        let old = target.results
        // 单位换算显示会四舍五入，没有真的改动时保留原来的克数。
        if set == nil || target.load.text(in: unit) != load.text(in: unit) { target.load = load }
        target.isWarmup = isWarmup
        target.isMaximalIntent = isWarmup && isMaximal
        target.isSuccessful = isSuccessful
        target.includeInLVP = includeInLVP
        target.rpe = rpe
        target.rir = rir
        if set == nil {
            if startsRest { target.restDeadline = Date().addingTimeInterval(Double(restSeconds)) }
            store.log(reps: reps, in: target)
        } else {
            if !hasVelocity, reps != target.summary.countedReps {
                store.replaceReps(of: target, with: (0..<reps).map { _ in RepResult(source: .log, status: .countOnly) })
            }
            store.finishEditing(target, reason: "修改组信息", previous: old)
        }
        dismiss()
    }
}
