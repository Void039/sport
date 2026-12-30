import SportKernel
import SwiftUI

struct RecordScreen: View {
    @State private var model: RecordModel
    @State private var asksOverride = false
    private let exercise: WorkoutExercise
    private let onDone: (UUID?) -> Void

    init(app: AppEnvironment, exercise: WorkoutExercise, options: RecordOptions, onDone: @escaping (UUID?) -> Void) {
        _model = State(initialValue: RecordModel(app: app, exercise: exercise, options: options))
        self.exercise = exercise
        self.onDone = onDone
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch model.stage {
            case .failed(let reason):
                ContentUnavailableView("无法录制", systemImage: "video.slash", description: Text(reason)).foregroundStyle(.white)
            default:
                if model.isCameraReady { live } else { ProgressView().tint(.white) }
            }
        }
        .environment(\.colorScheme, .dark)
        .toolbar {
            if !model.frame.isRecording && model.stage != .saving { ToolbarItem(placement: .cancellationAction) { Button("关闭") { onDone(nil) } } }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .interactiveDismissDisabled()
        .task { await model.start() }
        .onDisappear { model.stopEverything() }
        .onChange(of: model.finishedID) { if let id = model.finishedID { onDone(id) } }
        .confirmationDialog("预检没有全部通过", isPresented: $asksOverride, titleVisibility: .visible) {
            Button("仍要录制") { model.record() }
        } message: { Text(model.frame.issues.map(\.explanation).joined(separator: "\n") + "\n这组会标记为“预检未通过”。") }
    }

    private var live: some View {
        ZStack {
            CameraPreview(camera: model.camera) { model.rotated($0) }.ignoresSafeArea()
            TrackingOverlay(frame: model.frame).ignoresSafeArea()
            if model.needsCircle && showsEditor {
                CircleEditor(circle: $model.circle, contentSize: model.frame.imageSize, isSnapped: model.frame.outline != nil && model.frame.isTrusted).ignoresSafeArea()
            }
            VStack(spacing: 0) {
                HUD(model: model)
                Spacer()
                controls
            }
        }
    }

    private var showsEditor: Bool {
        switch model.frame.phase {
        case .aiming, .needsCalibration: true
        case .calibrating, .tracking: false
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if let m = model.message { banner(m, .orange) }
            if !model.frame.isRecording && !model.frame.issues.isEmpty { banner(model.frame.issues.map(\.explanation).joined(separator: "；"), .yellow) }
            if model.asksToEnd {
                HStack {
                    Text("这组结束了吗？30 秒后自动停止").font(.subheadline)
                    Spacer()
                    Button("继续") { model.keepGoing() }.buttonStyle(.bordered)
                    Button("结束") { model.stop() }.buttonStyle(.borderedProminent)
                }
                .padding(12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
            Text(hint).font(.subheadline).multilineTextAlignment(.center).foregroundStyle(.white)
            HStack(spacing: 28) {
                if needsCalibrateButton {
                    Button(model.frame.isRecording ? "重新标定" : "标定") { model.calibrate() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(model.needsCircle && model.circle == nil)
                } else if model.isTracking && !model.frame.isRecording {
                    Button("重新标定") { model.calibrate() }.buttonStyle(.bordered).controlSize(.large)
                }
                if model.frame.isRecording || model.isTracking || model.isVideoOnly { recordButton }
            }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    private var needsCalibrateButton: Bool { !model.isVideoOnly && (model.frame.phase == .aiming || model.frame.phase == .needsCalibration) }

    private var hint: String {
        if model.stage == .saving { return "正在保存…" }
        if model.isVideoOnly { return model.frame.isRecording ? "只录像，不测速" : "准备好后开始录像" }
        switch model.frame.phase {
        case .aiming: return model.needsCircle ? (model.circle == nil ? "点一下杠铃片中心，再把圈拖到外缘" : "让圈贴住外缘，变成绿色后标定") : "让贴纸完整露出，然后标定"
        case .calibrating(let p): return "保持杠铃片静止 \(Int(p * 100))%"
        case .tracking: return model.frame.isRecording ? (exercise.order == .olympic ? "录制中，录完后手动标记" : model.frame.isReady ? "" : "站稳后自动开始计次") : "已锁定，可以开始"
        case .needsCalibration: return "把圈放回杠铃片外缘，静止后重新标定"
        }
    }

    private var recordButton: some View {
        Button {
            if model.frame.isRecording { model.stop() } else if model.frame.issues.isEmpty { model.record() } else { asksOverride = true }
        } label: {
            ZStack {
                Circle().stroke(.white, lineWidth: 4).frame(width: 74, height: 74)
                RoundedRectangle(cornerRadius: model.frame.isRecording ? 8 : 30).fill(.red).frame(width: model.frame.isRecording ? 32 : 60, height: model.frame.isRecording ? 32 : 60)
            }
        }
        .disabled(model.stage == .saving || (!model.frame.isRecording && !model.canRecord))
        .accessibilityLabel(model.frame.isRecording ? "停止录制" : "开始录制")
    }

    private func banner(_ s: String, _ c: Color) -> some View {
        Text(s).font(.footnote.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity)
            .background(c.opacity(0.9), in: RoundedRectangle(cornerRadius: 10)).foregroundStyle(.black)
    }
}

private struct HUD: View {
    let model: RecordModel
    var body: some View {
        let last = model.reps.last, counted = model.reps.filter(\.isCounted).count
        VStack(alignment: .leading, spacing: 8) {
            if model.isLockLost && model.frame.isRecording {
                Label("跟丢了，速度已停止更新", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(.red)
            }
            if model.frame.isRecording && !model.isVideoOnly {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(primary(last)).font(.system(size: 76, weight: .bold, design: .rounded)).monospacedDigit().minimumScaleFactor(0.5).lineLimit(1)
                        Text(caption(last)).font(.footnote).foregroundStyle(.white.opacity(0.8))
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text("\(counted)").font(.system(size: 48, weight: .bold, design: .rounded)).monospacedDigit()
                        Text("次").font(.footnote)
                        if let l = model.lastLoss { Text("衰减 \(Format.percent(l))").font(.headline).foregroundStyle(model.hasReachedLoss ? .red : .white) }
                    }
                }
                Text("估算值，精度待验证").font(.caption2).foregroundStyle(.white.opacity(0.7))
            }
            if model.frame.isRecording { Text(Format.clock(model.frame.elapsed)).font(.caption).monospacedDigit() }
        }
        .foregroundStyle(.white)
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    private func primary(_ r: RepResult?) -> String {
        if let a = model.lastSpoken { return SpeedFormat.text(Double(a.hundredths) / 100) }
        return r == nil ? "—" : r!.status == .incomplete ? "未完成" : "—"
    }
    private func caption(_ r: RepResult?) -> String {
        guard let r else { return "等待第一次" }
        if let a = model.lastSpoken { return "\(a.metric.rawValue) m/s" + (a.isSubstitute ? " · 推进段判定不确定" : "") }
        return r.issues.first?.explanation ?? "这次没有速度"
    }
}

private struct TrackingOverlay: View {
    let frame: PipelineFrame
    /// 画圈阶段由编辑圈显示，重新标定前旧轮廓已不可信。
    private var showsOutline: Bool {
        switch frame.phase {
        case .calibrating, .tracking: true
        case .aiming, .needsCalibration: false
        }
    }
    var body: some View {
        Canvas { context, size in
            guard let m = AspectFitMapping(content: frame.imageSize, container: Vector2(size.width, size.height)) else { return }
            if showsOutline, let o = frame.outline {
                var p = Path()
                for i in 0...72 {
                    let a = Double(i) / 72 * 2 * .pi, r = o.radius(at: a), q = m.toView(Vector2(o.cx + r * cos(a), o.cy + r * sin(a)))
                    if i == 0 { p.move(to: CGPoint(x: q.x, y: q.y)) } else { p.addLine(to: CGPoint(x: q.x, y: q.y)) }
                }
                context.stroke(p, with: .color(frame.isTrusted ? .green : .orange), lineWidth: 2.5)
            }
            var path = Path()
            for (i, c) in frame.path.enumerated() {
                let q = m.toView(c), p = CGPoint(x: q.x, y: q.y)
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            context.stroke(path, with: .color(.green.opacity(0.9)), lineWidth: 3)
        }
        .allowsHitTesting(false)
    }
}
