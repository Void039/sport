import SportKernel
import SwiftUI

/// 导入视频测速：选起始帧、画圈、确认竖直方向，然后逐帧分析。
struct OfflineSetupScreen: View {
    @Environment(AppEnvironment.self) private var app
    let exercise: WorkoutExercise
    let picked: VideoImporter.Picked
    let onDone: (UUID?) -> Void

    @State private var info: VideoInfo?
    @State private var loader: FrameLoader?
    @State private var image: CGImage?
    @State private var frame = 0.0
    @State private var circle: PlateOutline?
    @State private var tilt = 0.0
    @State private var weight: Double?
    @State private var diameterMm: Double? = 450
    @State private var progress: Double?
    @State private var failure: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 12) {
            if let info {
                ZStack {
                    Color.black
                    if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
                    PlumbLine(tilt: tilt)
                    CircleEditor(circle: $circle, contentSize: info.displaySize)
                }
                .frame(maxHeight: .infinity)
                Form {
                    if let note = picked.note { Text(note).font(.footnote).foregroundStyle(.orange) }
                    LabeledContent("起始画面") { Slider(value: $frame, in: 0...Double(max(info.frameCount - 1, 1)), step: 1) }
                    LabeledContent("竖直参考线") { Slider(value: $tilt, in: -10...10, step: 0.5) }
                    NumberField(title: "杠铃片直径", unit: "毫米", value: $diameterMm)
                    NumberField(title: "重量", unit: app.store.profile.unit.rawValue, value: $weight)
                    if info.timing.verdict == .timeUnverified { Text(info.timing.verdict.explanation).font(.footnote).foregroundStyle(.red) }
                }
                .frame(height: 300)
            } else if failure == nil { ProgressView("正在读取视频") }
            if let failure { Text(failure).font(.footnote).foregroundStyle(.red).padding(.horizontal) }
        }
        .navigationTitle("导入 \(exercise.nameSnapshot)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消", action: cancel) }
            ToolbarItem(placement: .confirmationAction) {
                if let progress { ProgressView(value: progress).frame(width: 80) } else { Button("开始分析", action: analyze).disabled(!canAnalyze) }
            }
        }
        .safeAreaInset(edge: .bottom) { Text("选一帧杠铃片静止且完整露出的画面，之后要保持静止半秒以上").font(.footnote).padding(8).frame(maxWidth: .infinity).background(.bar) }
        .task { await load() }
        .task(id: Int(frame)) { await show(Int(frame)) }
        .interactiveDismissDisabled()
    }

    private var canAnalyze: Bool { circle != nil && weight != nil && (150...600).contains(diameterMm ?? 0) && info?.timing.verdict != .timeUnverified && progress == nil }

    private func load() async {
        guard info == nil else { return }
        weight = exercise.orderedSets.last?.load.value(in: app.store.profile.unit)
        diameterMm = app.store.profile.defaultPlateDiameterM * 1000
        do {
            let i = try await VideoInspector.inspect(MediaLibrary.url(picked.fileName))
            loader = FrameLoader(info: i)
            info = i
            await show(0)
        } catch { failure = error.localizedDescription }
    }

    private func show(_ i: Int) async {
        guard let loader, let info, i < info.frameCount else { return }
        if let x = try? await loader.image(frame: i) { image = x }
    }

    private func cancel() {
        task?.cancel()
        MediaLibrary.remove(picked.fileName)
        onDone(nil)
    }

    private func analyze() {
        guard let info, let circle, let weight, let diameterMm else { return }
        failure = nil
        progress = 0
        let a = tilt * .pi / 180, up = Vector2(sin(a), -cos(a)), store = app.store
        let setup = SetConfiguration(order: exercise.order, minimumROM: store.exercise(id: exercise.exerciseID)?.minimumROM ?? 0.15, historyROM: store.historyROM(exerciseKey: exercise.exerciseKey))
        let request = OfflineRequest(info: info, drawn: circle, startFrame: Int(frame), plateDiameter: diameterMm / 1000, up: up, setup: setup)
        let draft = SetDraft(workoutExerciseID: exercise.id, load: Load(weight, store.profile.unit)), journal = app.journal, name = picked.fileName
        try? app.container.mainContext.save()
        task = Task {
            do {
                let r = try await Task.detached(priority: .userInitiated) {
                    try await OfflineAnalyzer.run(request) { p in Task { @MainActor in if progress != nil { progress = p } } }
                }.value
                let id = UUID()
                await save(r, id: id, info: info, draft: draft, setup: setup, name: name, journal: journal)
                onDone(id)
            } catch is CancellationError {} catch { failure = error.localizedDescription }
            progress = nil
        }
    }

    private func save(_ r: OfflineResult, id: UUID, info: VideoInfo, draft: SetDraft, setup: SetConfiguration, name: String, journal: RecordingJournal) async {
        let asset = AssetDraft(isImported: true, kind: "barbell", width: info.encodedSize.x, height: info.encodedSize.y, turn: info.turn)
        let tier = info.timing.tier ?? .fps60, bytes = MediaLibrary.size(name), origin = info.timeline.originTick, scale = info.timeline.timescale
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            journal.submit { w in
                await w.begin(recordingID: id, set: draft, tracker: .visionTap, tier: tier, setup: setup, isVideoOnly: false, isEngineeringOnly: false, asset: asset, fileName: name)
                await w.addCalibration(recordingID: id, index: 0, start: r.samples.first?.time.seconds ?? 0, snapshot: r.snapshot, exposure: 0, iso: 0, format: "imported", issues: [])
                for (n, i) in stride(from: 0, to: r.samples.count, by: 600).enumerated() {
                    await w.append(recordingID: id, sequence: n, samples: Array(r.samples[i..<min(i + 600, r.samples.count)]))
                }
                await w.checkpoint(recordingID: id, reps: r.reps, spoken: [:], events: [])
                let file = FinishedFile(bytes: bytes, originTick: origin, timescale: scale, timing: info.timing, playbackOffset: Double(origin) / Double(scale))
                await w.finish(recordingID: id, duration: info.seconds(frame: info.frameCount - 1), boundaries: r.boundaries,
                               diagnostics: CaptureDiagnostics(frames: r.samples.count, staticNoiseMm: r.snapshot.staticNoise * 1000), file: file,
                               failure: r.backgroundMoved ? "检测到机位移动，其后的画面不测速" : nil)
                c.resume()
            }
        }
    }
}

/// 竖直参考线，用来核对拍摄时手机是否歪斜。
private struct PlumbLine: View {
    let tilt: Double
    var body: some View {
        GeometryReader { g in
            Path { p in
                p.move(to: CGPoint(x: g.size.width / 2, y: 0))
                p.addLine(to: CGPoint(x: g.size.width / 2, y: g.size.height))
            }
            .stroke(.cyan.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, dash: [6, 6]))
            .rotationEffect(.degrees(tilt))
        }
        .allowsHitTesting(false)
    }
}
