import SportKernel
import SwiftUI

/// 录制前的选择。同一次训练里会记住上一组的设置。
struct RecordOptions {
    var weight: Double?
    var isWarmup = false
    var isMaximal = false
    var includeInLVP = true
    var announceMetric = VelocityMetric.mpv
    var lossMetric = VelocityMetric.mcv
    var lossThreshold: Double?
    var plateDiameter = 0.45
    var usesTag = false
    var tagID = 0
    /// 检测角点间的实测边长，毫米。
    var tagEdgeMm: Double?
    var isVideoOnly = false
    var frameRate = 60

    var target: TrackingTarget { usesTag ? .tag(id: tagID, edge: (tagEdgeMm ?? 60) / 1000) : .plate(diameter: plateDiameter) }
}

struct RecordFlow: View {
    @Environment(AppEnvironment.self) private var app
    let exercise: WorkoutExercise
    /// 传回录制 ID 则进入复核；取消时为空。
    let onDone: (UUID?) -> Void
    @State private var options = RecordOptions()
    @State private var isLive = false

    var body: some View {
        NavigationStack {
            if isLive {
                RecordScreen(app: app, exercise: exercise, options: options, onDone: onDone)
            } else {
                RecordSetupForm(options: $options, exercise: exercise, unit: app.store.profile.unit, isVoiceReady: app.isVoiceReady) { isLive = true }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { onDone(nil) } } }
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        let p = app.store.profile
        options.plateDiameter = p.defaultPlateDiameterM
        guard let last = exercise.orderedSets.last else { return }
        options.weight = last.load.value(in: p.unit)
        options.announceMetric = last.velocityMetric
        options.lossMetric = last.velocityLossMetric
        options.lossThreshold = last.targetVelocityLossPct
    }
}

struct RecordSetupForm: View {
    @Binding var options: RecordOptions
    let exercise: WorkoutExercise
    let unit: WeightUnit
    let isVoiceReady: Bool
    let onStart: () -> Void
    @State private var usesCustomPlate = false
    @State private var customMm: Double?

    var body: some View {
        Form {
            Section {
                NumberField(title: "重量", unit: unit.rawValue, value: $options.weight)
                Toggle("热身组", isOn: $options.isWarmup)
                if options.isWarmup { Toggle("全力向心", isOn: $options.isMaximal) }
                if exercise.order != .olympic { Toggle("纳入负荷速度曲线", isOn: $options.includeInLVP) }
            }
            Section {
                Picker("杠铃片直径", selection: Binding(get: { usesCustomPlate ? 0 : options.plateDiameter }, set: { usesCustomPlate = $0 == 0; if $0 > 0 { options.plateDiameter = $0 } })) {
                    Text("450 毫米").tag(0.45)
                    Text("350 毫米").tag(0.35)
                    Text("250 毫米").tag(0.25)
                    Text("自定义").tag(0.0)
                }
                if usesCustomPlate {
                    NumberField(title: "实测直径", unit: "毫米", value: $customMm)
                        .onChange(of: customMm) { if let c = customMm { options.plateDiameter = c / 1000 } }
                }
            } footer: { Text("请量朝向手机那一面最外侧的片。直径差 1%，速度就差 1%。") }
            if exercise.order != .olympic {
                Section {
                    Picker("播报", selection: $options.announceMetric) { ForEach(VelocityMetric.allCases.reversed(), id: \.self) { Text($0.title).tag($0) } }
                    Picker("速度衰减提醒", selection: $options.lossThreshold) {
                        Text("不提醒").tag(Double?.none)
                        ForEach([10.0, 15, 20, 25, 30, 40], id: \.self) { Text("\(Int($0))%").tag(Double?.some($0)) }
                    }
                    if options.lossThreshold != nil { Picker("衰减口径", selection: $options.lossMetric) { ForEach(VelocityMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) } } }
                } footer: {
                    Text(options.lossThreshold == nil ? "推进段判定不确定时，会改报 MCV 并先说“均速”。" : "衰减默认按 MCV 计算。文献里按 MPV 制定的阈值不能直接套用。")
                }
            } else {
                Section { Text("奥举动作不自动记次和播报。录完后在回放里手动标出起点和终点，可得到峰值速度和行程。").font(.footnote).foregroundStyle(.secondary) }
            }
            Section {
                Toggle("只录像，不测速", isOn: $options.isVideoOnly)
                Picker("帧率", selection: $options.frameRate) { Text("60 fps").tag(60); Text("120 fps").tag(120) }
                Toggle("用贴纸追踪（工程对照）", isOn: $options.usesTag)
                if options.usesTag {
                    Stepper("贴纸编号 \(options.tagID)", value: $options.tagID, in: 0...29)
                    NumberField(title: "检测边长", unit: "毫米", value: $options.tagEdgeMm)
                }
            } header: { Text("更多") } footer: {
                if options.usesTag { Text("检测边长是图案外框黑边的长度，等于完整图案的 6/8。贴纸结果只作对照，不进入曲线和纪录。") }
            }
            if !isVoiceReady { Section { Label("提示音还在准备，稍后即可播报", systemImage: "speaker.wave.2").font(.footnote).foregroundStyle(.secondary) } }
        }
        .navigationTitle("录制 \(exercise.nameSnapshot)")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button(action: onStart) { Text("打开相机").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding()
                .background(.bar)
                .disabled(!isValid)
        }
    }

    private var isValid: Bool {
        guard let w = options.weight, w >= 0 else { return false }
        if options.usesTag { return (options.tagEdgeMm ?? 0) >= 20 }
        return (0.15...0.6).contains(options.plateDiameter) && !(usesCustomPlate && customMm == nil)
    }
}
