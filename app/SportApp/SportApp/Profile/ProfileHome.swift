import Charts
import SportKernel
import SwiftData
import SwiftUI

struct ProfileHome: View {
    @Environment(AppEnvironment.self) private var app
    @AppStorage(PreferenceKey.announceSpeed) private var announces = true
    @AppStorage(PreferenceKey.trimAfterConfirm) private var trims = true
    @AppStorage(PreferenceKey.restSeconds) private var restSeconds = 150
    @State private var exported: ExportedFiles?
    @State private var alert: AlertMessage?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { BodyScreen(profile: app.store.profile) } label: { Label("身体参数", systemImage: "figure") }
                    NavigationLink { WeightScreen() } label: { Label("体重记录", systemImage: "scalemass") }
                }
                Section {
                    Toggle("播报速度", isOn: $announces)
                    Stepper("组间休息 \(Format.clock(Double(restSeconds)))", value: $restSeconds, in: 30...600, step: 15)
                    NavigationLink("试听提示音") { VoiceTestScreen() }
                } header: { Text("训练") } footer: { Text("关闭后只停报数字，跟丢和截停提示仍会响。蓝牙耳机可能有明显延迟。") }
                Section {
                    Toggle("确认后裁掉首尾空镜", isOn: $trims)
                    NavigationLink { StorageScreen() } label: { Label("视频空间", systemImage: "internaldrive") }
                    Button("导出 CSV", systemImage: "square.and.arrow.up", action: export)
                } header: { Text("数据") } footer: { Text("只裁剪本机录制的杠铃视频，保留首末动作前后各 1.5 秒。导入的原片不会裁剪。") }
                Section {
                    NavigationLink("原型实测") { DiagnosticsScreen() }
                    LabeledContent("算法版本", value: AlgorithmConfig.current.version)
                } footer: { Text("内测版。速度、高度和力量估值都没有经过独立设备验证。") }
            }
            .navigationTitle("我的")
            .toolbar { GlobalImportButton() }
            .sheet(item: $exported) { ShareSheet(items: $0.urls) }
            .alert(item: $alert) { Alert(title: Text($0.title), message: Text($0.detail)) }
        }
    }

    private func export() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "export-\(Int(Date().timeIntervalSince1970))", directoryHint: .isDirectory)
        do { exported = ExportedFiles(urls: try Exporter(context: app.container.mainContext).export(to: folder)) } catch { alert = AlertMessage(title: "导出失败", detail: error.localizedDescription) }
    }
}

struct ExportedFiles: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct BodyScreen: View {
    @Environment(AppEnvironment.self) private var app
    @Bindable var profile: UserProfile

    var body: some View {
        Form {
            Section {
                TextField("姓名", text: $profile.name)
                Picker("性别", selection: $profile.sex) {
                    Text("未填写").tag(String?.none)
                    Text("男").tag(String?.some("male"))
                    Text("女").tag(String?.some("female"))
                    Text("其他").tag(String?.some("other"))
                }
                Picker("重量单位", selection: Binding(get: { profile.unit }, set: { profile.unit = $0 })) { ForEach(WeightUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            }
            Section {
                NumberField(title: "身高", unit: "cm", value: cm($profile.heightM))
                NumberField(title: "腿长", unit: "cm", value: cm($profile.legLengthM))
                NumberField(title: "90° 起始蹲高", unit: "cm", value: cm($profile.squatStartHeightM))
                NumberField(title: "膝肩距", unit: "cm", value: cm($profile.kneeShoulderM))
            } footer: { Text("没量过的留空即可。相关测评会先存草稿，并提示缺哪一项。") }
            Section {
                NumberField(title: "默认杠铃片直径", unit: "毫米", value: Binding(get: { profile.defaultPlateDiameterM * 1000 }, set: { if let v = $0, (150...600).contains(v) { profile.defaultPlateDiameterM = v / 1000 } }))
            }
        }
        .navigationTitle("身体参数")
        .onDisappear { profile.updatedAt = Date(); try? app.container.mainContext.save() }
    }
    private func cm(_ b: Binding<Double?>) -> Binding<Double?> { Binding(get: { b.wrappedValue.map { $0 * 100 } }, set: { b.wrappedValue = $0.flatMap { $0 > 0 ? $0 / 100 : nil } }) }
}

struct WeightScreen: View {
    @Environment(AppEnvironment.self) private var app
    @Query(filter: #Predicate<BodyMeasurement> { !$0.isTombstoned }, sort: \BodyMeasurement.measuredAt, order: .reverse) private var items: [BodyMeasurement]
    @State private var value: Double?
    @State private var date = Date()
    @State private var notes = ""
    @State private var fieldID = UUID()

    var body: some View {
        let unit = app.store.profile.unit
        List {
            Section("新增") {
                NumberField(title: "体重", unit: unit.rawValue, value: $value).id(fieldID)
                DatePicker("测量时间", selection: $date, in: ...Date())
                TextField("备注", text: $notes)
                Button("保存") { add(unit) }.disabled(!(20...400).contains(value.map { Load($0, unit).kilograms } ?? 0))
            }
            if items.count > 1 {
                Section {
                    Chart(items) { LineMark(x: .value("日期", $0.measuredAt), y: .value("体重", Load($0.massKg, .kg).value(in: unit))); PointMark(x: .value("日期", $0.measuredAt), y: .value("体重", Load($0.massKg, .kg).value(in: unit))) }
                        .chartYScale(domain: .automatic(includesZero: false))
                        .chartYAxisLabel(unit.rawValue)
                        .frame(height: 180)
                        .accessibilityLabel("体重变化")
                }
            }
            Section("历史") {
                ForEach(items) { m in
                    LabeledContent { Text(Format.kilograms(m.massKg, unit)).monospacedDigit() } label: {
                        Text(Format.day(m.measuredAt))
                        if !m.notes.isEmpty { Text(m.notes).font(.caption) }
                    }
                    .swipeActions { Button("删除", role: .destructive) { m.isTombstoned = true; m.updatedAt = Date(); try? app.container.mainContext.save() } }
                }
            }
        }
        .navigationTitle("体重记录")
    }

    private func add(_ unit: WeightUnit) {
        guard let value else { return }
        app.container.mainContext.insert(BodyMeasurement(measuredAt: date, massKg: Load(value, unit).kilograms, notes: notes))
        try? app.container.mainContext.save()
        self.value = nil
        notes = ""
        fieldID = UUID()
    }
}

struct VoiceTestScreen: View {
    @Environment(AppEnvironment.self) private var app
    var body: some View {
        List {
            Section {
                Button("0.52") { app.announcer.play([.digit(0), .point, .digit(5), .digit(2)]) }
                Button("均速 0.38") { app.announcer.play([.meanPrefix, .digit(0), .point, .digit(3), .digit(8)]) }
                Button("截停提示") { app.announcer.play([.stopSet]) }
                Button("跟丢告警") { app.announcer.play([.lockLost], isUrgent: true) }
                Button("换组提示") { app.announcer.play([.askEndSet]) }
            } footer: { Text(app.isVoiceReady ? "播报时会短暂压低其他音乐。" : "提示音还没有准备好。请确认系统已安装中文语音。") }
            Section { LabeledContent("当前输出", value: app.announcer.routeName) }
            if app.announcer.isBluetooth { Section { Label("正在使用蓝牙，播报可能延迟", systemImage: "wave.3.right").font(.footnote).foregroundStyle(.orange) } }
        }
        .navigationTitle("试听提示音")
    }
}

struct StorageScreen: View {
    @Environment(AppEnvironment.self) private var app
    @Query(sort: \LocalMediaFile.createdAt, order: .reverse) private var files: [LocalMediaFile]
    @State private var removing: LocalMediaFile?
    @State private var asksAll = false

    private var ready: [LocalMediaFile] { files.filter { $0.state == .ready } }

    var body: some View {
        List {
            Section {
                LabeledContent("视频占用", value: Format.bytes(ready.reduce(0) { $0 + $1.byteCount }))
                LabeledContent("手机剩余", value: Format.bytes(MediaLibrary.freeBytes))
                Button("清理全部已确认的视频", role: .destructive) { asksAll = true }.disabled(confirmed.isEmpty)
            } footer: { Text("只删除本应用保存的视频副本，不影响相册原片。成绩、轨迹和标记都会保留。") }
            Section("视频") {
                if ready.isEmpty { Text("没有视频").foregroundStyle(.secondary) }
                ForEach(ready) { f in
                    LabeledContent { Text(Format.bytes(f.byteCount)).monospacedDigit() } label: {
                        Text(title(f))
                        Text(f.createdAt.formatted(date: .abbreviated, time: .shortened) + (f.isTrimmed ? " · 已裁剪" : "")).font(.caption)
                    }
                    .swipeActions { Button("清理", role: .destructive) { removing = f } }
                }
            }
        }
        .navigationTitle("视频空间")
        .confirmationDialog("清理这段视频？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("清理", role: .destructive) { if let f = removing { clean([f]) } }
        } message: { Text("清理后不能再回放，跳跃也不能重新标记。") }
        .confirmationDialog("清理 \(confirmed.count) 段视频？", isPresented: $asksAll, titleVisibility: .visible) {
            Button("清理", role: .destructive) { clean(confirmed) }
        } message: { Text("待复核的组和测评草稿的视频会保留。") }
    }

    private var confirmed: [LocalMediaFile] { ready.filter { !isPending($0) } }
    private func recordings(_ f: LocalMediaFile) -> [SetRecording] {
        let id: UUID? = f.assetID
        return (try? app.container.mainContext.fetch(FetchDescriptor<SetRecording>(predicate: #Predicate { $0.mediaAssetID == id }))) ?? []
    }
    private func assessments(_ f: LocalMediaFile) -> [AssessmentRecord] {
        ((try? app.container.mainContext.fetch(FetchDescriptor<AssessmentRecord>())) ?? []).filter { a in a.orderedTrials.contains { $0.trial?.assetID == f.assetID } }
    }
    private func isPending(_ f: LocalMediaFile) -> Bool { recordings(f).contains { $0.state != .confirmed } || assessments(f).contains(where: \.isDraft) }
    private func title(_ f: LocalMediaFile) -> String {
        if let s = recordings(f).first?.workoutSet { return "\(s.exercise?.nameSnapshot ?? "杠铃") \(s.load.text(in: app.store.profile.unit))" + (s.isConfirmed ? "" : "（待复核）") }
        return assessments(f).first.map { $0.kind.title } ?? "跳跃视频"
    }
    private func clean(_ list: [LocalMediaFile]) {
        for f in list { MediaLibrary.remove(f.fileName); f.state = .cleaned; f.byteCount = 0 }
        try? app.container.mainContext.save()
        removing = nil
    }
}

/// 设计里标为“必须实测”的几个假设，用真机录制后在这里看结果。
struct DiagnosticsScreen: View {
    @Environment(AppEnvironment.self) private var app
    @Query(sort: \LocalAudioTrace.at, order: .reverse) private var audio: [LocalAudioTrace]
    @Query(sort: \SetRecording.startedAt, order: .reverse) private var recordings: [SetRecording]
    @State private var comparison: [BoundaryComparison] = []

    var body: some View {
        let active = audio.prefix(200).compactMap(\.requestToActiveMs), render = audio.prefix(200).compactMap(\.requestToRenderMs)
        List {
            Section {
                row("激活会话", active, limit: 35)
                row("到起音（估计）", render, limit: 105)
                LabeledContent("样本数", value: "\(active.count)")
                Button("连续试播 20 次") { Task { for i in 0..<20 { app.announcer.play([.digit(0), .point, .digit(i % 10), .digit(5)]); try? await Task.sleep(nanoseconds: 2_500_000_000) } } }
            } header: { Text("播报") } footer: { Text("预算：激活不超过 35 毫秒，输出链路不超过 70 毫秒。实际起音要用另一台设备录音测量，请分别在静音和播放音乐时各测一轮。") }
            Section {
                ForEach(recordings.prefix(10)) { r in
                    if let d = Payload.decode(CaptureDiagnostics.self, r.diagnosticsPayload) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.startedAt.formatted(date: .abbreviated, time: .shortened)).font(.subheadline)
                            Text("出帧到追踪完成 P50 \(ms(d.trackLatencyP50))，P95 \(ms(d.trackLatencyP95)) · 单帧处理 P95 \(ms(d.processP95))").font(.caption)
                            Text("\(d.frames) 帧，相机丢 \(d.droppedByCamera)，写入跳过 \(d.skippedByWriter) · 静置噪声 \(d.staticNoiseMm.map { String(format: "%.2f 毫米", $0) } ?? "—")").font(.caption).foregroundStyle(.secondary)
                        }
                        .monospacedDigit()
                    }
                }
            } header: { Text("追踪") } footer: { Text("预算：出帧、追踪和粗触发合计不超过 37 毫秒。静置噪声超过 1 毫米时不给 MPV。") }
            Section {
                Button("用最近 20 组计算") { compare() }
                if !comparison.isEmpty {
                    let d = comparison.map(\.differencePercent)
                    LabeledContent("动作数", value: "\(d.count)")
                    LabeledContent("中位差", value: String(format: "%+.1f%%", d.percentile(0.5) ?? 0))
                    LabeledContent("P95", value: String(format: "%+.1f%%", d.percentile(0.95) ?? 0))
                }
            } header: { Text("起止口径差") } footer: { Text("本应用按 0.04 m/s 判定起止，与“速度从零到零”的设备相比 MCV 会偏高。这里给出差多少。") }
        }
        .navigationTitle("原型实测")
    }

    private func row(_ title: String, _ v: [Double], limit: Double) -> some View {
        let p95 = v.percentile(0.95)
        return LabeledContent(title) { Text("P50 \(ms(v.percentile(0.5))) · P95 \(ms(p95))").monospacedDigit().foregroundStyle((p95 ?? 0) > limit ? .red : .primary) }
    }
    private func ms(_ v: Double?) -> String { v.map { String(format: "%.0f ms", $0) } ?? "—" }

    private func compare() {
        comparison = recordings.prefix(20).flatMap { r -> [BoundaryComparison] in
            guard let set = r.workoutSet, let samples = try? app.store.trace(of: r), !samples.isEmpty else { return [] }
            let a = TraceAnalyzer(samples: samples, tier: r.tier, staticNoise: 0)
            return set.results.filter(\.hasUsableVelocity).compactMap { BoundaryComparison(rep: $0, analyzer: a) }
        }
    }
}
