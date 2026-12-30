import Foundation
import Observation
import SportKernel
import SwiftData

/// 复核页的工作副本。所有修改先在内存里进行，确认后一次写入并留下修订记录。
@MainActor
@Observable
final class ReviewModel {
    @ObservationIgnored let store: WorkoutStore
    @ObservationIgnored let recording: SetRecording
    @ObservationIgnored let set: WorkoutSet
    @ObservationIgnored let samples: [TrackSample]
    @ObservationIgnored let analyzer: TraceAnalyzer
    @ObservationIgnored let asset: MediaAsset?
    @ObservationIgnored private let original: [RepResult]
    @ObservationIgnored private var undoStack: [[RepResult]] = []

    private(set) var reps: [RepResult]
    private(set) var canUndo = false
    var playback: PlaybackModel?
    var trimWarning: String?
    /// 位移曲线的抽样点，按连续段分组。
    let curve: [CurvePoint]
    let duration: Double

    struct CurvePoint: Identifiable { let id: Int; let t: Double; let y: Double; let segment: Int }

    init?(recordingID: UUID, store: WorkoutStore) {
        guard let r = store.recording(id: recordingID), let s = r.workoutSet else { return nil }
        self.store = store
        recording = r
        set = s
        asset = store.asset(id: r.mediaAssetID)
        samples = (try? store.trace(of: r)) ?? []
        let first = (r.calibrations ?? []).min { $0.index < $1.index }?.snapshot
        analyzer = TraceAnalyzer(samples: samples, tier: r.tier, staticNoise: first?.staticNoise ?? 0)
        original = s.results
        reps = s.results
        duration = max(r.durationS, samples.last?.time.seconds ?? 0, 0.1)
        curve = ReviewModel.makeCurve(analyzer)
        if let f = MediaLibrary.playable(assetID: r.mediaAssetID, in: store.context) {
            let end = r.trimEndTick.flatMap { r.sourceTimescale > 0 ? Double($0) / Double(r.sourceTimescale) : nil }
            playback = PlaybackModel(url: f.url, offset: f.file.playbackOffset, duration: end ?? duration)
        }
    }

    private static func makeCurve(_ a: TraceAnalyzer) -> [CurvePoint] {
        let step = max(a.times.count / 700, 1)
        var out: [CurvePoint] = []
        for (k, s) in a.segments.enumerated() {
            for i in stride(from: s.range.lowerBound, to: s.range.upperBound, by: step) { out.append(CurvePoint(id: i, t: a.times[i], y: a.heights[i], segment: k)) }
        }
        return out
    }

    var order: MovementOrder { self.set.exercise?.order ?? .eccentricFirst }
    var isEdited: Bool { reps != original }
    var hasTrace: Bool { !curve.isEmpty }
    var summary: SetSummary { SetSummary(reps: reps, lossMetric: set.velocityLossMetric) }
    var frameDuration: Double { asset?.timing?.medianInterval ?? 1 / Double(recording.tier.rawValue) }
    /// 录制内没有可信轨迹时只能纯计次。
    var isCountOnly: Bool { !hasTrace }

    func display(_ p: Vector2) -> Vector2 {
        guard let asset else { return p }
        return asset.turn.toDisplay(p, encoded: Vector2(asset.pixelWidth, asset.pixelHeight))
    }

    // MARK: 修改

    private func apply(_ new: [RepResult]) {
        guard new != reps else { return }
        undoStack.append(reps)
        reps = new
        canUndo = true
    }
    func undo() {
        guard let last = undoStack.popLast() else { return }
        reps = last
        canUndo = !undoStack.isEmpty
    }
    func setDeleted(_ deleted: Bool, _ id: UUID) { apply(RepEditing.setDeleted(deleted, id, in: reps)) }
    func excludeFrom(_ id: UUID) { apply(RepEditing.excludeFrom(id, in: reps)) }

    func previous(of id: UUID) -> RepResult? {
        guard let i = reps.firstIndex(where: { $0.id == id }) else { return nil }
        return reps[..<i].last { $0.exclusion == nil && $0.movementStart != nil }
    }
    func mergeWithPrevious(_ id: UUID) {
        guard let p = previous(of: id) else { return }
        apply(RepEditing.merge(p.id, with: id, in: reps, analyzer: analyzer, order: order))
    }

    /// 补回漏计的一次。与已有动作重叠时返回冲突数量，不写入。
    func insert(_ range: ClosedRange<Double>) -> Int {
        let r = analyzer.resettle(roughly: range, order: order), c = RepEditing.conflicts(r, in: reps)
        if c.isEmpty { apply(RepEditing.insert(r, in: reps)) }
        return c.count
    }
    /// 奥举：用户逐帧给定起点和终点。
    func insertOlympic(start: Double, end: Double) -> Int {
        let r = analyzer.resettle(exactly: ManualBounds(start: start, end: end, isOlympic: true)), c = RepEditing.conflicts(r, in: reps)
        if c.isEmpty { apply(RepEditing.insert(r, in: reps)) }
        return c.count
    }
    func addCountOnly() { apply(reps + [RepResult(source: .countOnly, status: .countOnly, isManuallyEdited: true)]) }

    // MARK: 确认

    func trimDecision(isEnabled: Bool) -> TrimDecision {
        TrimPlanner.decide(isConfirmed: true, isImported: asset?.isImported ?? true, isBarbell: asset?.kindRaw == "barbell", isShared: isShared, isEnabled: isEnabled,
                           duration: duration, reps: reps)
    }
    private var isShared: Bool {
        guard let id = recording.mediaAssetID else { return true }
        let q = FetchDescriptor<SetRecording>(predicate: #Predicate { $0.mediaAssetID == id })
        return ((try? store.context.fetchCount(q)) ?? 2) > 1
    }

    func confirm() {
        let edited = isEdited
        if edited { store.replaceReps(of: set, with: reps) }
        set.isConfirmed = true
        recording.reviewedAt = Date()
        recording.state = .confirmed
        if let t = reps.filter({ $0.exclusion == .outsideSet }).compactMap(\.movementStart).min() { recording.setEndSeconds = t } else { recording.setEndSeconds = nil }
        store.finishEditing(set, reason: edited ? "复核修改" : nil, previous: edited ? original : nil)
    }

    /// 先写好新文件并核对，再切换指针，最后才删旧文件。任何一步失败都保留原片。
    func trim(_ decision: TrimDecision) async {
        guard case .trim(let a, let b) = decision, recording.trimStartTick == nil, let f = MediaLibrary.playable(assetID: recording.mediaAssetID, in: store.context) else { return }
        playback?.stop()
        do {
            let out = try await VideoTrimmer.trim(f.url, start: a, end: b)
            let old = f.file.fileName, scale = Double(recording.sourceTimescale)
            f.file.fileName = out.fileName
            f.file.byteCount = out.bytes
            f.file.isTrimmed = true
            f.file.playbackOffset = -out.firstSourceSeconds
            recording.trimStartTick = Int64((out.firstSourceSeconds * scale).rounded())
            recording.trimEndTick = Int64((out.lastSourceSeconds * scale).rounded())
            do {
                try store.context.save()
                MediaLibrary.remove(old)
            } catch {
                store.context.rollback()
                MediaLibrary.remove(out.fileName)
                throw error
            }
        } catch { trimWarning = "没有裁剪，完整视频已保留：\(error.localizedDescription)" }
    }
}
