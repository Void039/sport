import SportKernel
import SwiftData
import SwiftUI

struct ExerciseLibrary: View {
    @Query(filter: #Predicate<ExerciseRecord> { !$0.isTombstoned }, sort: \ExerciseRecord.sortIndex) private var exercises: [ExerciseRecord]
    @State private var search = ""
    @State private var creates = false

    var body: some View {
        List(exercises.filter { $0.matches(search) }) { e in
            NavigationLink { ExerciseDetail(exercise: e) } label: { ExerciseRow(exercise: e) }
        }
        .searchable(text: $search, prompt: "动作名称")
        .navigationTitle("动作库")
        .toolbar { Button("新建动作", systemImage: "plus") { creates = true } }
        .sheet(isPresented: $creates) { NewExerciseSheet() }
    }
}

struct ExercisePicker: View {
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<ExerciseRecord> { !$0.isTombstoned }, sort: \ExerciseRecord.sortIndex) private var exercises: [ExerciseRecord]
    @State private var search = ""
    let onPick: (ExerciseRecord) -> Void

    var body: some View {
        NavigationStack {
            List(exercises.filter { $0.matches(search) }) { e in
                Button { onPick(e); dismiss() } label: { ExerciseRow(exercise: e) }.buttonStyle(.plain)
            }
            .searchable(text: $search, prompt: "动作名称")
            .navigationTitle("选择动作")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

private extension ExerciseRecord {
    func matches(_ s: String) -> Bool {
        s.isEmpty || name.localizedCaseInsensitiveContains(s) || (catalog?.aliases ?? []).contains { $0.localizedCaseInsensitiveContains(s) }
    }
}

private struct ExerciseRow: View {
    let exercise: ExerciseRecord
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(exercise.name)
            Text([exercise.order.title, exercise.isCustom ? "自定义" : nil].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct NewExerciseSheet: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var order = MovementOrder.eccentricFirst
    @State private var tracking = TrackingMode.barbell

    var body: some View {
        NavigationStack {
            Form {
                TextField("动作名称", text: $name)
                Picker("动作顺序", selection: $order) { ForEach(MovementOrder.allCases, id: \.self) { Text($0.title).tag($0) } }
                Picker("追踪方式", selection: $tracking) { ForEach([TrackingMode.barbell, .none], id: \.self) { Text($0.title).tag($0) } }
                Section { Text("自定义动作没有参考最低速度，录入个人记录后才能给出估值。").font(.footnote).foregroundStyle(.secondary) }
            }
            .navigationTitle("新建动作")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
        }
    }

    private func save() {
        let d = ExerciseDefinition(id: UUID().uuidString, name: name.trimmingCharacters(in: .whitespaces), order: order, tracking: tracking, isCustom: true)
        app.container.mainContext.insert(ExerciseRecord(definition: d, sortIndex: 1000))
        try? app.container.mainContext.save()
        dismiss()
    }
}

struct ExerciseDetail: View {
    @Environment(AppEnvironment.self) private var app
    @Bindable var exercise: ExerciseRecord
    @State private var addsMVT = false

    var body: some View {
        let unit = app.store.profile.unit, records = app.store.records(exerciseKey: exercise.exerciseKey)
        List {
            Section("个人纪录") {
                LabeledContent("最高正式估值", value: records.bestEstimate.map { "\(Format.kilograms($0.value, unit)) · \(Format.day($0.date))" } ?? "暂无")
                LabeledContent("成功完成的最大负重", value: records.heaviestLoad.map { "\(Format.kilograms($0.value, unit)) · \(Format.day($0.date))" } ?? "暂无")
                NavigationLink("负荷速度曲线") { ProfileCurveScreen(exercise: exercise) }
            }
            Section {
                Picker("动作顺序", selection: Binding(get: { exercise.order }, set: { exercise.order = $0; exercise.updatedAt = Date() })) {
                    ForEach(MovementOrder.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("追踪方式", selection: Binding(get: { exercise.tracking }, set: { exercise.tracking = $0 })) {
                    ForEach([TrackingMode.barbell, .none], id: \.self) { Text($0.title).tag($0) }
                }
            } header: { Text("设置") } footer: { Text("更改动作顺序后按新动作统计，原来的历史和纪录保留在原顺序下。") }
            if exercise.order != .olympic {
                ForEach(VelocityMetric.allCases, id: \.self) { metric in mvt(metric) }
                Section { Button("录入个人最低速度", systemImage: "plus") { addsMVT = true } } footer: {
                    Text("最低速度（MVT）是做单次最大重量时的速度。在两个不同训练日各测一次后，估值才算正式。只影响之后的训练，不改动历史。")
                }
            }
            if exercise.isCustom {
                Section { Button("删除这个动作", role: .destructive) { exercise.isTombstoned = true; try? app.container.mainContext.save() } } footer: { Text("已有训练记录会保留。") }
            }
        }
        .navigationTitle(exercise.name)
        .sheet(isPresented: $addsMVT) { MVTSheet(exercise: exercise) }
        .onDisappear { try? app.container.mainContext.save() }
    }

    @ViewBuilder
    private func mvt(_ metric: VelocityMetric) -> some View {
        let personal = exercise.personalMVTs.filter { $0.metric == metric }, reference = exercise.catalog?.reference(metric)
        Section("最低速度 \(metric.rawValue)") {
            if let r = reference {
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("参考值", value: r.isRange ? "\(Format.speed(r.low))–\(Format.speed(r.high)) m/s" : "\(Format.speed(r.low)) m/s")
                    Text(r.limitation).font(.caption).foregroundStyle(.secondary)
                    ForEach(r.sources, id: \.url) { s in if let u = URL(string: s.url) { Link(s.note, destination: u).font(.caption) } }
                }
            } else { Text(exercise.catalog?.referenceNote ?? "没有可靠的参考值").foregroundStyle(.secondary) }
            ForEach(personal) { p in
                LabeledContent {
                    Text("\(Format.speed(p.value)) m/s").monospacedDigit()
                } label: {
                    Text(p.day)
                    Text(p.isAppMeasured ? "本应用实测" : "手动填写：\(p.manualSource ?? "未注明")").font(.caption)
                }
                .swipeActions { Button("删除", role: .destructive) { exercise.personalMVTs.removeAll { $0.id == p.id } } }
            }
        }
    }
}

/// 录入个人 MVT：优先从已确认的单次最大重量里选，也可以手动填写来源。
struct MVTSheet: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    let exercise: ExerciseRecord
    @State private var metric = VelocityMetric.mpv
    @State private var value: Double?
    @State private var source = ""
    @State private var date = Date()

    var body: some View {
        let singles = app.store.maximalSingles(exerciseKey: exercise.exerciseKey), unit = app.store.profile.unit
        NavigationStack {
            Form {
                Picker("口径", selection: $metric) { ForEach(VelocityMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                Section {
                    if singles.isEmpty { Text("还没有已确认的单次试举").foregroundStyle(.secondary) }
                    ForEach(singles, id: \.rep.id) { s in
                        if let v = s.rep.velocity(metric) {
                            let used = exercise.personalMVTs.contains { $0.sourceRepID == s.rep.id && $0.metric == metric }
                            Button {
                                add(PersonalMVTRecord(metric: metric, value: v, day: History.day(s.set.completedAt, timeZone: .current), sourceRepID: s.rep.id))
                            } label: {
                                LabeledContent("\(s.set.load.text(in: unit)) · \(Format.day(s.set.completedAt))", value: used ? "已录入" : "\(Format.speed(v)) m/s")
                            }
                            .disabled(used)
                        }
                    }
                } header: { Text("从单次最大重量选择") } footer: { Text("请只选真正尽全力、已是极限重量的那一次。") }
                Section {
                    NumberField(title: "速度", unit: "m/s", value: $value)
                    DatePicker("测量日期", selection: $date, in: ...Date(), displayedComponents: .date)
                    TextField("来源，例如 拉线编码器", text: $source)
                    Button("保存手动值") {
                        guard let value else { return }
                        add(PersonalMVTRecord(metric: metric, value: value, day: History.day(date, timeZone: .current), manualSource: source))
                    }
                    .disabled(value == nil || !(0.03...1).contains(value!) || source.trimmingCharacters(in: .whitespaces).isEmpty)
                } header: { Text("手动填写") } footer: { Text("其他设备的起止口径可能不同，用手动值得到的估值始终标为参考。") }
            }
            .navigationTitle("个人最低速度")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }

    private func add(_ r: PersonalMVTRecord) {
        app.store.addPersonalMVT(r, to: exercise)
        dismiss()
    }
}
