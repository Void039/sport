import SportKernel
import SwiftUI

struct JumpTestScreen: View {
    @Environment(AppEnvironment.self) private var app
    let target: JumpTarget
    @State private var model: JumpTestModel?
    var body: some View {
        NavigationStack { if let model { JumpTestContent(model: model, initial: target.initial) } else { ProgressView() } }
            .onAppear { if model == nil { model = JumpTestModel(kind: target.kind, app: app, record: target.record) } }
    }
}

private struct JumpTestContent: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: JumpTestModel
    let initial: VideoImporter.Picked?
    @State private var cover: Cover?
    @State private var hasAddedInitial = false
    @State private var isReading = false
    @State private var alert: AlertMessage?
    @State private var asksDiscard = false

    private enum Cover: Identifiable {
        case record, mark(MarkTarget)
        var id: String { switch self { case .record: "record"; case .mark(let t): t.id.uuidString } }
    }

    var body: some View {
        List {
            Section {
                NumberField(title: "体重", unit: "kg", value: $model.bodyMassKg)
                if let d = model.bodyMassDate, !Calendar.current.isDateInToday(d) { Text("体重来自 \(Format.day(d)) 的记录，请确认是否仍然准确").font(.caption).foregroundStyle(.orange) }
                if model.kind == .dj { NumberField(title: "跳箱高度", unit: "cm", value: $model.boxHeightCm) }
                NumberField(title: "附加负荷", unit: model.unit.rawValue, value: $model.extraLoad)
            }
            Section {
                Button("录制 240 fps", systemImage: "video.fill") { cover = .record }.disabled(!Platform.canCapture)
                ImportVideoButton(onPicked: { p in Task { await add(p.fileName, isImported: true, note: p.note) } }) { Label("导入慢动作原片", systemImage: "square.and.arrow.down") }
                if isReading { HStack { ProgressView(); Text("正在读取每一帧的时间") } }
            }
            ForEach(Array(model.media.enumerated()), id: \.element.id) { i, m in mediaSection(i, m) }
            result
            Section { AccuracyNote() }
        }
        .navigationTitle(model.kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("关闭") { if model.isChanged { asksDiscard = true } else { dismiss() } } }
            ToolbarItem(placement: .confirmationAction) { Button(model.summary.validCount == 0 ? "存草稿" : "保存", action: save).disabled(model.trials.isEmpty) }
        }
        .fullScreenCover(item: $cover) { c in
            switch c {
            case .record:
                JumpRecordScreen { name in
                    cover = nil
                    if let name { Task { await add(name, isImported: false, note: nil) } }
                }
            case .mark(let t): NavigationStack { JumpMarkScreen(model: model, target: t) }
            }
        }
        .task {
            guard let initial, !hasAddedInitial else { return }
            hasAddedInitial = true
            await add(initial.fileName, isImported: true, note: initial.note)
        }
        .alert(item: $alert) { Alert(title: Text($0.title), message: Text($0.detail)) }
        .confirmationDialog("放弃这次修改？", isPresented: $asksDiscard, titleVisibility: .visible) {
            Button("放弃", role: .destructive) { model.discard(); dismiss() }
        } message: { Text("新录制和新导入的视频副本会一起删除。") }
        .interactiveDismissDisabled()
    }

    @ViewBuilder
    private func mediaSection(_ i: Int, _ m: JumpTestModel.Media) -> some View {
        Section {
            if let t = m.timing, t.verdict != .highSpeed { Label(t.verdict.explanation, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange) }
            if let n = m.note { Text(n).font(.footnote).foregroundStyle(.secondary) }
            ForEach(Array(model.trials.enumerated()).filter { $0.element.assetID == m.id }, id: \.element.id) { n, t in
                TrialRow(index: n + 1, trial: t, result: model.result(t), kind: model.kind) { model.setIncluded($0, t.id) }
                    .contentShape(Rectangle())
                    .onTapGesture { open(m, trial: t) }
                    .swipeActions { Button("删除", role: .destructive) { model.remove(t.id) } }
            }
            Button("标记一次试跳", systemImage: "plus") { open(m, trial: nil) }.disabled(m.fileName == nil)
        } header: { Text("视频 \(i + 1)" + (m.fileName == nil ? "（已清理）" : "")) }
    }

    private var result: some View {
        let s = model.summary, best = model.trials.first { $0.id == s.bestTrialID }.map { model.result($0) }
        return Section("成绩") {
            if s.validCount == 0 { Text("还没有有效试跳").foregroundStyle(.secondary) } else {
                HStack {
                    MetricCell(title: model.kind == .dj ? "最佳 RSI" : "最高跳高", value: model.kind.score(s.primaryScore), isMain: true)
                    MetricCell(title: "平均（\(s.validCount) 次）", value: model.kind.score(s.mean))
                }
                HStack {
                    if model.kind == .dj {
                        MetricCell(title: "该次跳高", value: Format.centimeters(best?.height), unit: "cm")
                        MetricCell(title: "该次触地", value: Format.seconds(best?.contactTime, digits: 3), unit: "s")
                    }
                    MetricCell(title: "该次滞空", value: Format.seconds(best?.flightTime, digits: 3), unit: "s")
                }
            }
        }
    }

    private func open(_ m: JumpTestModel.Media, trial: JumpTrial?) {
        isReading = true
        Task {
            do { cover = .mark(MarkTarget(assetID: m.id, info: try await model.loadInfo(m.id), trial: trial)) } catch { alert = AlertMessage(title: "打不开视频", detail: error.localizedDescription) }
            isReading = false
        }
    }

    private func add(_ name: String, isImported: Bool, note: String?) async {
        isReading = true
        do {
            let m = try await model.addMedia(fileName: name, isImported: isImported, note: note)
            // 等录制页完全收起再打开标记页。
            try? await Task.sleep(nanoseconds: 600_000_000)
            if let info = m.info { cover = .mark(MarkTarget(assetID: m.id, info: info, trial: nil)) }
        } catch { alert = AlertMessage(title: "无法使用这段视频", detail: error.localizedDescription) }
        isReading = false
    }

    private func save() {
        do { try model.commit(); dismiss() } catch { alert = AlertMessage(title: "保存失败", detail: error.localizedDescription) }
    }
}

struct MarkTarget: Identifiable {
    let id = UUID()
    let assetID: UUID
    let info: VideoInfo
    let trial: JumpTrial?
}

private struct TrialRow: View {
    let index: Int
    let trial: JumpTrial
    let result: JumpResult
    let kind: JumpProtocol
    let onInclude: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("第 \(index) 跳").font(.subheadline.weight(.semibold))
                Spacer()
                Text(kind.score(kind == .dj ? result.rsi : result.height)).font(.headline).monospacedDigit().foregroundStyle(result.isValid ? .primary : .secondary)
            }
            HStack(spacing: 14) {
                Text("滞空 \(Format.seconds(result.flightTime, digits: 3)) s")
                if kind == .dj {
                    Text("触地 \(Format.seconds(result.contactTime, digits: 3)) s")
                    Text("跳高 \(Format.centimeters(result.height)) cm")
                }
            }
            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            ForEach(result.issues, id: \.self) { Text($0.explanation).font(.caption).foregroundStyle(.orange) }
            Toggle("计入成绩", isOn: Binding(get: { trial.isIncluded }, set: onInclude)).font(.caption)
        }
    }
}

/// 逐帧标记。标记点落在“变化前后两帧”的中点，屏幕上选的是变化后的第一帧。
struct JumpMarkScreen: View {
    @Environment(\.dismiss) private var dismiss
    let model: JumpTestModel
    let target: MarkTarget
    @State private var loader: FrameLoader?
    @State private var image: CGImage?
    @State private var frame = 0
    @State private var events: [JumpRole: ContactEvent] = [:]
    @State private var postureAccepted = true
    @State private var alert: AlertMessage?
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    private var info: VideoInfo { target.info }
    private var trial: JumpTrial {
        model.makeTrial(id: target.trial?.id ?? newID, assetID: target.assetID, info: info, touchdown: events[.touchdown], takeoff: events[.takeoff], landing: events[.landing], postureAccepted: postureAccepted)
    }
    @State private var newID = UUID()

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Color.black
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .scaleEffect(min(max(zoom * pinch, 1), 6), anchor: .bottom)
                }
            }
            .clipped()
            .gesture(MagnifyGesture().updating($pinch) { v, s, _ in s = v.magnification }.onEnded { zoom = min(max(zoom * $0.magnification, 1), 6) })
            VStack(spacing: 10) {
                Text("第 \(frame + 1) / \(info.frameCount) 帧 · \(Format.seconds(info.seconds(frame: frame), digits: 3)) s").font(.caption).monospacedDigit()
                Slider(value: Binding(get: { Double(frame) }, set: { frame = Int($0) }), in: 0...Double(max(info.frameCount - 1, 1)), step: 1).accessibilityLabel("画面位置")
                HStack(spacing: 14) {
                    stepButton("−10", -10); stepButton("−1", -1); stepButton("+1", 1); stepButton("+10", 10)
                }
                ForEach(model.kind.steps, id: \.role) { s in markRow(s.role, s.text) }
                Toggle("起跳和落地时身体姿态一致", isOn: $postureAccepted).font(.footnote)
                preview
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .navigationTitle("标记试跳")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("完成", action: finish).disabled(events[.takeoff] == nil || events[.landing] == nil) }
        }
        .alert(item: $alert) { Alert(title: Text($0.title), message: Text($0.detail)) }
        .onAppear(perform: load)
        .task(id: frame) { if let l = loader, let x = try? await l.image(frame: frame), !Task.isCancelled { image = x } }
    }

    private func load() {
        guard loader == nil else { return }
        let l = FrameLoader(info: info)
        loader = l
        if let t = target.trial {
            events[.touchdown] = t.touchdown
            events[.takeoff] = t.takeoff
            events[.landing] = t.landing
            postureAccepted = t.postureAccepted
            frame = t.takeoff?.afterFrame ?? 0
        }
        Task { if let x = try? await l.image(frame: frame) { image = x } }
    }

    private func stepButton(_ title: String, _ n: Int) -> some View {
        Button(title) { frame = min(max(frame + n, 0), info.frameCount - 1) }.buttonStyle(.bordered).monospacedDigit().buttonRepeatBehavior(.enabled)
    }

    private func markRow(_ role: JumpRole, _ text: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(role.rawValue).font(.subheadline.weight(.semibold))
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let e = events[role] { Button("第 \(e.afterFrame + 1) 帧") { frame = e.afterFrame }.font(.caption).monospacedDigit() }
            Button(events[role] == nil ? "标记" : "重标") { events[role] = ContactEvent(afterFrame: frame, timeline: info.timeline) }.buttonStyle(.bordered).disabled(frame == 0)
        }
    }

    @ViewBuilder
    private var preview: some View {
        if events[.takeoff] != nil && events[.landing] != nil {
            let r = JumpEngine(model.kind).evaluate(trial, media: info.timing)
            HStack {
                Text("滞空 \(Format.seconds(r.flightTime, digits: 3)) s · 跳高 \(Format.centimeters(r.height)) cm").monospacedDigit()
                if let v = r.rsi { Text("RSI \(String(format: "%.2f", v))").monospacedDigit() }
            }
            .font(.subheadline.weight(.medium))
            ForEach(r.issues, id: \.self) { Text($0.explanation).font(.caption).foregroundStyle(.orange) }
        }
    }

    private func finish() {
        var t = trial
        t.isIncluded = target.trial?.isIncluded ?? true
        if model.save(t) { dismiss() } else { alert = AlertMessage(title: "与另一次试跳重叠", detail: "同一次跳跃不能标记两遍。请检查标记的位置。") }
    }
}

/// 240 fps 录制页。
struct JumpRecordScreen: View {
    let onDone: (String?) -> Void
    @State private var camera = CameraController()
    @State private var recorder: PlainRecorder?
    @State private var isRecording = false
    @State private var isSaving = false
    @State private var startedAt: Date?
    @State private var failure: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let failure {
                ContentUnavailableView("无法录制", systemImage: "video.slash", description: Text(failure)).foregroundStyle(.white)
            } else if recorder != nil {
                CameraPreview(camera: camera) { _ in }.ignoresSafeArea()
            } else { ProgressView().tint(.white) }
            VStack {
                HStack {
                    Button("关闭") { onDone(nil) }.disabled(isRecording || isSaving)
                    Spacer()
                    if let startedAt { Text(timerInterval: startedAt...startedAt.addingTimeInterval(3600), countsDown: false).monospacedDigit() }
                }
                .padding()
                Spacer()
                Text(isSaving ? "正在保存…" : "手机放在脚踝高度，正对侧面，全程露出双脚").font(.subheadline).multilineTextAlignment(.center)
                if recorder != nil {
                    Button { toggle() } label: {
                        ZStack {
                            Circle().stroke(.white, lineWidth: 4).frame(width: 74, height: 74)
                            RoundedRectangle(cornerRadius: isRecording ? 8 : 30).fill(.red).frame(width: isRecording ? 32 : 60, height: isRecording ? 32 : 60)
                        }
                    }
                    .disabled(isSaving)
                    .accessibilityLabel(isRecording ? "停止录制" : "开始录制")
                    .padding()
                }
            }
            .foregroundStyle(.white)
        }
        .interactiveDismissDisabled()
        .task {
            do {
                try await camera.start(.jump)
                recorder = PlainRecorder(camera: camera)
            } catch { failure = error.localizedDescription }
        }
        .onDisappear { camera.stop() }
    }

    private func toggle() {
        guard let recorder else { return }
        if !isRecording {
            recorder.start()
            isRecording = true
            startedAt = Date()
            return
        }
        isRecording = false
        isSaving = true
        startedAt = nil
        Task {
            do { onDone(try await recorder.stop()) } catch { failure = error.localizedDescription }
            isSaving = false
        }
    }
}
