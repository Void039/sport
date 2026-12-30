import Foundation
import SportKernel
import SwiftData

/// 录制期间的落盘。每条命令按顺序执行，动作结算后立即提交检查点，热停或闪退时已保存的部分可恢复。
@ModelActor
actor RecordingWriter {
    func begin(recordingID: UUID, set draft: SetDraft, tracker: TrackerKind, tier: FrameRateTier, setup: SetConfiguration, isVideoOnly: Bool, isEngineeringOnly: Bool, asset: AssetDraft, fileName: String) {
        let r = SetRecording(tracker: tracker, tier: tier)
        r.id = recordingID
        r.setupPayload = Payload.encode(setup)
        r.isVideoOnly = isVideoOnly
        r.state = .recording
        r.mediaAssetID = asset.id
        modelContext.insert(r)
        let exerciseID = draft.workoutExerciseID
        if let e = try? modelContext.fetch(FetchDescriptor<WorkoutExercise>(predicate: #Predicate { $0.id == exerciseID })).first {
            let s = WorkoutSet(position: (e.orderedSets.last?.position ?? -1) + 1, load: draft.load)
            s.isWarmup = draft.isWarmup
            s.isMaximalIntent = draft.isMaximalIntent
            s.includeInLVP = draft.includeInLVP
            s.velocityMetricRaw = setup.announceMetric.rawValue
            s.velocityLossMetricRaw = setup.velocityLossMetric.rawValue
            s.targetVelocityLossPct = setup.velocityLossThreshold
            s.isEngineeringOnly = isEngineeringOnly
            modelContext.insert(s)
            s.exercise = e
            r.workoutSet = s
        }
        let a = MediaAsset(isImported: asset.isImported, kind: asset.kind)
        a.id = asset.id
        a.pixelWidth = asset.width
        a.pixelHeight = asset.height
        a.turnRaw = asset.turn.rawValue
        modelContext.insert(a)
        let f = LocalMediaFile(assetID: asset.id, fileName: fileName)
        modelContext.insert(f)
        try? modelContext.save()
    }

    func addCalibration(recordingID: UUID, index: Int, start: Double, snapshot: CalibrationSnapshot, exposure: Double, iso: Double, format: String, issues: [PrecheckIssue]) {
        guard let r = recording(recordingID) else { return }
        let c = CalibrationRecord(index: index, startSeconds: start, snapshot: snapshot)
        c.exposureS = exposure
        c.iso = iso
        c.formatNote = format
        c.precheckIssues = issues.map(\.rawValue).joined(separator: " ")
        modelContext.insert(c)
        c.recording = r
        try? modelContext.save()
    }

    func append(recordingID: UUID, sequence: Int, samples: [TrackSample]) {
        guard let r = recording(recordingID), let first = samples.first, let last = samples.last, let d = try? TraceCompression.pack(samples) else { return }
        let c = TraceChunk(sequence: sequence, startTick: first.time.tick, endTick: last.time.tick, packed: d)
        modelContext.insert(c)
        c.recording = r
        r.chunkCount = sequence + 1
        r.sourceTimescale = Int(first.time.timescale)
        try? modelContext.save()
    }

    func checkpoint(recordingID: UUID, reps: [RepResult], spoken: [UUID: Announcement], events: [FeedbackDraft]) {
        guard let r = recording(recordingID), let set = r.workoutSet else { return }
        let old = Dictionary(uniqueKeysWithValues: (set.reps ?? []).map { ($0.id, $0) })
        for (i, x) in reps.enumerated() {
            let m = old[x.id] ?? { let n = RepMetric(index: i, result: x); modelContext.insert(n); n.workoutSet = set; return n }()
            m.index = i
            m.result = x
            if let a = spoken[x.id] { m.announcedMetricRaw = a.metric.rawValue; m.announcedHundredths = a.hundredths }
        }
        let ids = Set(reps.map(\.id))
        for m in old.values where !ids.contains(m.id) { modelContext.delete(m) }
        for d in events {
            if d.kind == .velocity, d.isRetraction {
                for f in r.feedback ?? [] where f.repID == d.repID { f.isRetracted = true }
                continue
            }
            let f = FeedbackEvent(kind: d.kind, at: d.at)
            f.repID = d.repID
            f.metricRaw = d.announcement?.metric.rawValue
            f.hundredths = d.announcement?.hundredths
            f.velocityLossMetricRaw = set.velocityLossMetricRaw
            f.velocityLossThresholdPct = set.targetVelocityLossPct
            f.velocityLossPct = d.velocityLoss
            f.failure = d.failure
            modelContext.insert(f)
            f.recording = r
        }
        try? modelContext.save()
    }

    func finish(recordingID: UUID, duration: Double, boundaries: [Double], diagnostics: CaptureDiagnostics, file: FinishedFile?, failure: String?) {
        guard let r = recording(recordingID) else { return }
        r.durationS = duration
        r.suspectedBoundariesPayload = Payload.encode(boundaries)
        r.failureNote = failure
        r.diagnosticsPayload = Payload.encode(diagnostics)
        r.state = .reviewPending
        r.workoutSet?.completedAt = Date()
        // 录完自动开始组间休息；导入的旧视频不需要。
        if asset(r.mediaAssetID)?.isImported == false {
            r.workoutSet?.restDeadline = Date().addingTimeInterval(Double(UserDefaults.standard.integer(forKey: PreferenceKey.restSeconds)))
        }
        if let id = r.mediaAssetID {
            let f = try? modelContext.fetch(FetchDescriptor<LocalMediaFile>(predicate: #Predicate { $0.assetID == id })).first
            let a = asset(id)
            // 写入成功且可读时才关联可播放文件。
            if let file {
                f?.state = .ready
                f?.byteCount = file.bytes
                f?.playbackOffset = file.playbackOffset
                a?.durationS = duration
                a?.originTick = file.originTick
                a?.timescale = Int(file.timescale)
                a?.timingPayload = file.timing.flatMap { Payload.encode($0) }
                r.originTick = file.originTick
            } else { f?.state = .unavailable }
        }
        try? modelContext.save()
    }

    private func asset(_ id: UUID?) -> MediaAsset? {
        guard let id else { return nil }
        return try? modelContext.fetch(FetchDescriptor<MediaAsset>(predicate: #Predicate { $0.id == id })).first
    }
    private func recording(_ id: UUID) -> SetRecording? {
        try? modelContext.fetch(FetchDescriptor<SetRecording>(predicate: #Predicate { $0.id == id })).first
    }
}

/// 录制开始前填好的组信息。组记录由录制写入器创建，录制没有真正开始就不会留下空组。
struct SetDraft: Sendable {
    var workoutExerciseID: UUID
    var load: Load
    var isWarmup = false
    var isMaximalIntent = false
    var includeInLVP = true
}

struct AssetDraft: Sendable {
    var id = UUID()
    var isImported: Bool
    var kind: String
    var width: Double
    var height: Double
    var turn: QuarterTurn = .none
}

/// 采集链路的耗时与丢帧。单位毫秒。
struct CaptureDiagnostics: Codable, Sendable, Equatable {
    var frames = 0
    var droppedByCamera = 0
    var skippedByWriter = 0
    var trackLatencyP50: Double?
    var trackLatencyP95: Double?
    var processP95: Double?
    var staticNoiseMm: Double?
}

struct FeedbackDraft: Sendable {
    var kind: FeedbackKind
    var at: Double
    var repID: UUID?
    var announcement: Announcement?
    var velocityLoss: Double?
    var isRetraction = false
    var failure: String?
}

struct FinishedFile: Sendable {
    var bytes: Int64
    var originTick: Int64
    var timescale: Int32
    var timing: MediaTimingReport?
    var playbackOffset = 0.0
}

/// 把采集队列发来的写入请求排成一条队，保证先后顺序。
final class RecordingJournal: Sendable {
    typealias Job = @Sendable (RecordingWriter) async -> Void
    private let continuation: AsyncStream<Job>.Continuation
    private let task: Task<Void, Never>

    init(container: ModelContainer) {
        let (stream, continuation) = AsyncStream<Job>.makeStream(bufferingPolicy: .unbounded)
        self.continuation = continuation
        task = Task.detached(priority: .utility) {
            let writer = RecordingWriter(modelContainer: container)
            for await job in stream { await job(writer) }
        }
    }
    func submit(_ job: @escaping Job) { continuation.yield(job) }
    /// 等前面的写入全部落盘。
    func close() async {
        continuation.finish()
        await task.value
    }
}
