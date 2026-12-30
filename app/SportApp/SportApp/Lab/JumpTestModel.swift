import Foundation
import Observation
import SportKernel
import SwiftData

/// 一次跳跃测评的工作副本。可以由一段或多段视频组成，每次试跳单独标记。
@MainActor
@Observable
final class JumpTestModel {
    struct Media: Identifiable {
        let id: UUID
        var fileName: String?
        var info: VideoInfo?
        var timing: MediaTimingReport?
        var isImported: Bool
        /// 还没有写进数据库，放弃时要删掉文件。
        var isNew: Bool
        var note: String?
    }

    let kind: JumpProtocol
    @ObservationIgnored private let app: AppEnvironment
    @ObservationIgnored private let record: AssessmentRecord?
    @ObservationIgnored private let original: [JumpTrial]
    private(set) var trials: [JumpTrial] = []
    private(set) var media: [Media] = []
    var bodyMassKg: Double?
    /// 体重记录的日期。不是当天时界面要提示确认。
    private(set) var bodyMassDate: Date?
    var boxHeightCm: Double? { didSet { for i in trials.indices { trials[i].boxHeight = boxHeight } } }
    var extraLoad: Double? { didSet { for i in trials.indices { trials[i].extraLoad = Load(extraLoad ?? 0, unit) } } }
    let unit: WeightUnit

    init(kind: JumpProtocol, app: AppEnvironment, record: AssessmentRecord? = nil) {
        self.kind = kind
        self.app = app
        self.record = record
        unit = app.store.profile.unit
        original = record?.orderedTrials.compactMap(\.trial) ?? []
        trials = original
        if let record {
            bodyMassKg = record.bodyMassKg
            boxHeightCm = original.compactMap(\.boxHeight).first.map { $0 * 100 }
            extraLoad = original.first.flatMap { $0.extraLoad.grams == 0 ? nil : $0.extraLoad.value(in: unit) }
            for id in Set(original.compactMap(\.assetID)) {
                let a = app.store.asset(id: id), f = MediaLibrary.playable(assetID: id, in: app.container.mainContext)
                media.append(Media(id: id, fileName: f?.file.fileName, info: nil, timing: a?.timing, isImported: a?.isImported ?? true, isNew: false, note: nil))
            }
        } else if let m = app.store.bodyMass(on: Date()) {
            bodyMassKg = m.massKg
            bodyMassDate = m.measuredAt
        }
    }

    private var boxHeight: Double? { boxHeightCm.map { $0 / 100 } }
    private var engine: JumpEngine { JumpEngine(kind) }
    func timing(of t: JumpTrial) -> MediaTimingReport? { media.first { $0.id == t.assetID }?.timing }
    func result(_ t: JumpTrial) -> JumpResult { engine.evaluate(t, media: timing(of: t)) }
    var summary: JumpSummary { engine.summarize(trials.map { ($0, result($0)) }) }
    var isChanged: Bool { trials != original || media.contains(where: \.isNew) }
    var isNew: Bool { record == nil }

    // MARK: 视频

    func addMedia(fileName: String, isImported: Bool, note: String?) async throws -> Media {
        do {
            let info = try await VideoInspector.inspect(MediaLibrary.url(fileName))
            let m = Media(id: UUID(), fileName: fileName, info: info, timing: info.timing, isImported: isImported, isNew: true, note: note)
            media.append(m)
            return m
        } catch {
            MediaLibrary.remove(fileName)
            throw error
        }
    }
    /// 旧记录打开时再读时间轴。
    func loadInfo(_ id: UUID) async throws -> VideoInfo {
        guard let i = media.firstIndex(where: { $0.id == id }), let name = media[i].fileName else { throw VideoError.unreadable("视频已清理") }
        if let info = media[i].info { return info }
        let info = try await VideoInspector.inspect(MediaLibrary.url(name))
        media[i].info = info
        media[i].timing = info.timing
        return info
    }

    // MARK: 试跳

    /// 按标记自动给出这一跳的区间：前后各留半秒，不侵入同一视频里相邻的试跳。
    func makeTrial(id: UUID, assetID: UUID, info: VideoInfo, touchdown: ContactEvent?, takeoff: ContactEvent?, landing: ContactEvent?, postureAccepted: Bool) -> JumpTrial {
        let events = [touchdown, takeoff, landing].compactMap { $0 }, half = Int64(info.timeline.timescale) / 2
        var start = max((events.map(\.beforeTick).min() ?? 0) - half, 0), end = min((events.map(\.afterTick).max() ?? half) + half, (info.timeline.ticks.last ?? 0) + 1)
        for o in trials where o.assetID == assetID && o.id != id {
            if let a = events.map(\.beforeTick).min(), o.endTick <= a { start = max(start, o.endTick) }
            if let b = events.map(\.afterTick).max(), o.startTick >= b { end = min(end, o.startTick) }
        }
        return JumpTrial(id: id, assetID: assetID, startTick: start, endTick: end, touchdown: kind.requiresTouchdown ? touchdown : nil, takeoff: takeoff, landing: landing,
                         isIncluded: true, postureAccepted: postureAccepted, boxHeight: kind == .dj ? boxHeight : nil, extraLoad: Load(extraLoad ?? 0, unit))
    }

    /// 与已有试跳重叠时拒绝，避免同一跳算两次。
    func save(_ t: JumpTrial) -> Bool {
        if trials.contains(where: { $0.id != t.id && $0.overlaps(t) }) { return false }
        if let i = trials.firstIndex(where: { $0.id == t.id }) { trials[i] = t } else { trials.append(t) }
        return true
    }
    func setIncluded(_ on: Bool, _ id: UUID) { if let i = trials.firstIndex(where: { $0.id == id }) { trials[i].isIncluded = on } }
    func remove(_ id: UUID) { trials.removeAll { $0.id == id } }

    // MARK: 保存

    /// 没有有效试跳时只存草稿，不参与历史最佳。
    func commit() throws {
        let context = app.container.mainContext, p = app.store.profile, s = summary
        let r = record ?? AssessmentRecord(kind: kind)
        if record == nil {
            context.insert(r)
            r.heightM = p.heightM
            r.legLengthM = p.legLengthM
            r.squatStartHeightM = p.squatStartHeightM
        } else if trials != original {
            context.insert(RevisionRecord(aggregateID: r.id, parentID: nil, reason: "修改试跳", snapshot: Payload.encode(original)))
            r.isManuallyEdited = true
        }
        r.bodyMassKg = bodyMassKg
        r.primaryScore = s.primaryScore
        r.mean = s.mean
        r.validCount = s.validCount
        r.isDraft = s.validCount == 0
        r.updatedAt = Date()
        for old in r.trials ?? [] { context.delete(old) }
        r.trials = trials.enumerated().map { i, t in
            let m = AssessmentTrial(index: i, trial: t, result: result(t))
            context.insert(m)
            return m
        }
        for i in media.indices where media[i].isNew {
            guard let info = media[i].info, let name = media[i].fileName else { continue }
            let a = MediaAsset(isImported: media[i].isImported, kind: "jump")
            a.id = media[i].id
            a.originDeviceID = PreferenceKey.currentDevice
            a.durationS = info.duration
            a.pixelWidth = info.encodedSize.x
            a.pixelHeight = info.encodedSize.y
            a.turnRaw = info.turn.rawValue
            a.timescale = Int(info.timeline.timescale)
            a.originTick = info.timeline.originTick
            a.timingPayload = Payload.encode(info.timing)
            context.insert(a)
            let f = LocalMediaFile(assetID: a.id, fileName: name)
            f.state = .ready
            f.byteCount = MediaLibrary.size(name)
            f.playbackOffset = Double(info.timeline.originTick) / Double(info.timeline.timescale)
            context.insert(f)
            media[i].isNew = false
        }
        try context.save()
    }

    func discard() { for m in media where m.isNew { if let n = m.fileName { MediaLibrary.remove(n) } } }
}
