import Foundation
import SportKernel
import SwiftData

/// 首个可运行库。以后改字段必须新建版本并补迁移步骤（技术规范 §3.3）。
///
/// 约束：业务 UUID 不加唯一约束；非可选字段都有默认值；关系全部可选并声明反向；删除只打墓碑。
enum SchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    /// 可以同步的结构化数据。P0 不启用 CloudKit。
    static var structured: [any PersistentModel.Type] {
        [UserProfile.self, BodyMeasurement.self, ExerciseRecord.self, WorkoutSession.self, WorkoutExercise.self, WorkoutSet.self, SetRecording.self,
         CalibrationRecord.self, TraceChunk.self, RepMetric.self, FeedbackEvent.self, LoadVelocityRecord.self, MediaAsset.self, AssessmentRecord.self,
         AssessmentTrial.self, RevisionRecord.self]
    }
    /// 永远只留在本机：文件位置与音频埋点。
    static var local: [any PersistentModel.Type] { [LocalMediaFile.self, LocalAudioTrace.self] }
    static var models: [any PersistentModel.Type] { structured + local }
}

enum SportMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [SchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

enum StoreFactory {
    static func make(inMemory: Bool = false) throws -> ModelContainer {
        let structured = ModelConfiguration("structured", schema: Schema(SchemaV1.structured), isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none)
        let local = ModelConfiguration("local", schema: Schema(SchemaV1.local), isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none)
        // 目前只有一个版本，不挂迁移计划：两个库各含一部分模型，提前挂上可能被判为未知版本。
        // 新增 SchemaV2 时再接入 SportMigrationPlan，并先在数据副本上验证。
        return try ModelContainer(for: Schema(versionedSchema: SchemaV1.self), configurations: [structured, local])
    }
}

/// 结构化载荷统一用 JSON，空载荷保持为 nil，不当作有效值。
enum Payload {
    static func encode<T: Encodable>(_ v: T) -> Data? { try? JSONEncoder().encode(v) }
    static func decode<T: Decodable>(_ type: T.Type, _ d: Data?) -> T? { d.flatMap { try? JSONDecoder().decode(type, from: $0) } }
}

@Model
final class UserProfile {
    var id: UUID = UUID()
    /// 固定逻辑键，跨设备合并时用它识别同一个人。
    var ownerKey: String = "profile/main"
    var name: String = ""
    var heightM: Double?
    var legLengthM: Double?
    var squatStartHeightM: Double?
    var kneeShoulderM: Double?
    var sex: String?
    var unitRaw: String = WeightUnit.kg.rawValue
    var defaultPlateDiameterM: Double = 0.45
    var updatedAt: Date = Date()
    var schemaVersion: Int = 1

    init() {}
    var unit: WeightUnit {
        get { WeightUnit(rawValue: unitRaw) ?? .kg }
        set { unitRaw = newValue.rawValue }
    }
}

@Model
final class BodyMeasurement {
    var id: UUID = UUID()
    var ownerKey: String = "profile/main"
    var measuredAt: Date = Date()
    var timeZoneID: String = TimeZone.current.identifier
    var massKg: Double = 0
    var notes: String = ""
    var isTombstoned: Bool = false
    var updatedAt: Date = Date()

    init(measuredAt: Date, massKg: Double, notes: String) {
        self.measuredAt = measuredAt
        self.massKg = massKg
        self.notes = notes
    }
}

@Model
final class ExerciseRecord {
    var id: UUID = UUID()
    /// 内置动作为稳定目录 ID，自定义动作为 UUID 字符串。
    var exerciseID: String = ""
    var name: String = ""
    var orderRaw: String = MovementOrder.eccentricFirst.rawValue
    var trackingRaw: String = TrackingMode.barbell.rawValue
    var minimumROM: Double = 0.15
    var slopeLow: Double = -0.025
    var slopeHigh: Double = -0.002
    var isCustom: Bool = false
    var sortIndex: Int = 0
    var personalMVTPayload: Data?
    var catalogVersion: String = ExerciseCatalog.version
    var isTombstoned: Bool = false
    var updatedAt: Date = Date()

    init(definition d: ExerciseDefinition, sortIndex: Int) {
        exerciseID = d.id
        name = d.name
        orderRaw = d.order.rawValue
        trackingRaw = d.tracking.rawValue
        minimumROM = d.minimumROM
        slopeLow = d.slopeRange.lowerBound
        slopeHigh = d.slopeRange.upperBound
        isCustom = d.isCustom
        self.sortIndex = sortIndex
    }

    var order: MovementOrder {
        get { MovementOrder(rawValue: orderRaw) ?? .eccentricFirst }
        set { orderRaw = newValue.rawValue }
    }
    var tracking: TrackingMode {
        get { TrackingMode(rawValue: trackingRaw) ?? .barbell }
        set { trackingRaw = newValue.rawValue }
    }
    /// 改动作顺序就是新变式，历史、曲线和纪录分开统计。
    var exerciseKey: String { ExerciseRecord.key(id: exerciseID, order: order) }
    static func key(id: String, order: MovementOrder) -> String { id + "#" + order.rawValue }
    var catalog: ExerciseDefinition? { ExerciseCatalog.definition(id: exerciseID) }
    var personalMVTs: [PersonalMVTRecord] {
        get { Payload.decode([PersonalMVTRecord].self, personalMVTPayload) ?? [] }
        set { personalMVTPayload = Payload.encode(newValue) }
    }
}

@Model
final class WorkoutSession {
    var id: UUID = UUID()
    var ownerKey: String = "profile/main"
    var startedAt: Date = Date()
    var endedAt: Date?
    var timeZoneID: String = TimeZone.current.identifier
    var bodyMassKg: Double?
    var notes: String = ""
    var isTombstoned: Bool = false
    var updatedAt: Date = Date()
    @Relationship(deleteRule: .nullify, inverse: \WorkoutExercise.session) var exercises: [WorkoutExercise]?
    @Relationship(deleteRule: .nullify, inverse: \LoadVelocityRecord.session) var profiles: [LoadVelocityRecord]?

    init(startedAt: Date, bodyMassKg: Double?) {
        self.startedAt = startedAt
        self.bodyMassKg = bodyMassKg
    }
    var orderedExercises: [WorkoutExercise] { (exercises ?? []).filter { !$0.isTombstoned }.sorted { $0.position < $1.position } }
    var day: String { History.day(startedAt, timeZone: TimeZone(identifier: timeZoneID) ?? .current) }
}

@Model
final class WorkoutExercise {
    var id: UUID = UUID()
    var position: Int = 0
    var exerciseID: String = ""
    var nameSnapshot: String = ""
    var orderRaw: String = MovementOrder.eccentricFirst.rawValue
    var trackingRaw: String = TrackingMode.barbell.rawValue
    var isTombstoned: Bool = false
    var session: WorkoutSession?
    @Relationship(deleteRule: .nullify, inverse: \WorkoutSet.exercise) var sets: [WorkoutSet]?

    init(position: Int, exercise: ExerciseRecord) {
        self.position = position
        exerciseID = exercise.exerciseID
        nameSnapshot = exercise.name
        orderRaw = exercise.orderRaw
        trackingRaw = exercise.trackingRaw
    }
    var order: MovementOrder { MovementOrder(rawValue: orderRaw) ?? .eccentricFirst }
    var tracking: TrackingMode { TrackingMode(rawValue: trackingRaw) ?? .barbell }
    var exerciseKey: String { ExerciseRecord.key(id: exerciseID, order: order) }
    var orderedSets: [WorkoutSet] { (sets ?? []).filter { !$0.isTombstoned }.sorted { $0.position < $1.position } }
}

@Model
final class WorkoutSet {
    var id: UUID = UUID()
    var position: Int = 0
    var loadG: Int = 0
    var isWarmup: Bool = false
    var isMaximalIntent: Bool = false
    var isSuccessful: Bool = true
    var includeInLVP: Bool = true
    /// 贴纸对照等未验证的录制。不进入曲线和纪录。
    var isEngineeringOnly: Bool = false
    var velocityMetricRaw: String = VelocityMetric.mpv.rawValue
    var velocityLossMetricRaw: String = VelocityMetric.mcv.rawValue
    var targetVelocityLossPct: Double?
    var rpe: Double?
    var rir: Int?
    var restDeadline: Date?
    var completedAt: Date = Date()
    /// 未确认的组只能回放，不进入曲线和纪录。
    var isConfirmed: Bool = false
    var isManuallyEdited: Bool = false
    var isTombstoned: Bool = false
    var revisionID: UUID = UUID()
    var updatedAt: Date = Date()
    var exercise: WorkoutExercise?
    @Relationship(deleteRule: .nullify, inverse: \RepMetric.workoutSet) var reps: [RepMetric]?
    @Relationship(deleteRule: .nullify, inverse: \SetRecording.workoutSet) var recording: SetRecording?

    init(position: Int, load: Load) {
        self.position = position
        loadG = load.grams
    }
    var load: Load {
        get { Load(grams: loadG) }
        set { loadG = newValue.grams }
    }
    var velocityMetric: VelocityMetric { VelocityMetric(rawValue: velocityMetricRaw) ?? .mpv }
    var velocityLossMetric: VelocityMetric { VelocityMetric(rawValue: velocityLossMetricRaw) ?? .mcv }
    var orderedReps: [RepMetric] { (reps ?? []).sorted { $0.index < $1.index } }
    var results: [RepResult] { orderedReps.compactMap(\.result) }
    var summary: SetSummary { SetSummary(reps: results, lossMetric: velocityLossMetric) }
}

@Model
final class SetRecording {
    var id: UUID = UUID()
    var mediaAssetID: UUID?
    /// draft → recording → finalizing → reviewPending → confirmed，另有 failed。
    var stateRaw: String = RecordingState.draft.rawValue
    var trackerRaw: String = TrackerKind.visionTap.rawValue
    var startedAt: Date = Date()
    var durationS: Double = 0
    var sourceTimescale: Int = 0
    var originTick: Int64 = 0
    var tierRaw: Int = 60
    var setupPayload: Data?
    var algorithmVersion: String = AlgorithmConfig.current.version
    var isVideoOnly: Bool = false
    var suspectedBoundariesPayload: Data?
    var setEndSeconds: Double?
    var reviewedAt: Date?
    var trimStartTick: Int64?
    var trimEndTick: Int64?
    var chunkCount: Int = 0
    /// 帧数、丢帧和处理耗时，供原型实测查看。
    var diagnosticsPayload: Data?
    var failureNote: String?
    var workoutSet: WorkoutSet?
    @Relationship(deleteRule: .nullify, inverse: \CalibrationRecord.recording) var calibrations: [CalibrationRecord]?
    @Relationship(deleteRule: .nullify, inverse: \TraceChunk.recording) var chunks: [TraceChunk]?
    @Relationship(deleteRule: .nullify, inverse: \FeedbackEvent.recording) var feedback: [FeedbackEvent]?

    init(tracker: TrackerKind, tier: FrameRateTier) {
        trackerRaw = tracker.rawValue
        tierRaw = tier.rawValue
    }
    var state: RecordingState {
        get { RecordingState(rawValue: stateRaw) ?? .draft }
        set { stateRaw = newValue.rawValue }
    }
    var tier: FrameRateTier { FrameRateTier(rawValue: tierRaw) ?? .fps60 }
    var setup: SetConfiguration? { Payload.decode(SetConfiguration.self, setupPayload) }
    var suspectedBoundaries: [Double] { Payload.decode([Double].self, suspectedBoundariesPayload) ?? [] }
}

enum RecordingState: String, Codable, Sendable { case draft, recording, finalizing, reviewPending, confirmed, failed }
enum TrackerKind: String, Codable, Sendable { case visionTap, aprilTag, none }

@Model
final class CalibrationRecord {
    var id: UUID = UUID()
    var index: Int = 0
    var startSeconds: Double = 0
    var snapshotPayload: Data?
    var exposureS: Double = 0
    var iso: Double = 0
    var formatNote: String = ""
    var precheckIssues: String = ""
    var recording: SetRecording?
    init(index: Int, startSeconds: Double, snapshot: CalibrationSnapshot) {
        self.index = index
        self.startSeconds = startSeconds
        snapshotPayload = Payload.encode(snapshot)
    }
    var snapshot: CalibrationSnapshot? { Payload.decode(CalibrationSnapshot.self, snapshotPayload) }
}

@Model
final class TraceChunk {
    var id: UUID = UUID()
    var sequence: Int = 0
    var startTick: Int64 = 0
    var endTick: Int64 = 0
    var formatVersion: Int = 1
    /// LZFSE 压缩后的轨迹，内部自带校验和。
    @Attribute(.externalStorage) var packed: Data?
    var recording: SetRecording?
    init(sequence: Int, startTick: Int64, endTick: Int64, packed: Data) {
        self.sequence = sequence
        self.startTick = startTick
        self.endTick = endTick
        self.packed = packed
    }
}

@Model
final class RepMetric {
    var id: UUID = UUID()
    var index: Int = 0
    var resultPayload: Data?
    /// 当时实际播报的口径与数值。人工修订不改写它们。
    var announcedMetricRaw: String?
    var announcedHundredths: Int?
    var workoutSet: WorkoutSet?
    init(index: Int, result: RepResult) {
        id = result.id
        self.index = index
        resultPayload = Payload.encode(result)
    }
    var result: RepResult? {
        get { Payload.decode(RepResult.self, resultPayload) }
        set { resultPayload = newValue.flatMap(Payload.encode) }
    }
}

@Model
final class FeedbackEvent {
    var id: UUID = UUID()
    var kindRaw: String = FeedbackKind.velocity.rawValue
    var at: Double = 0
    var repID: UUID?
    var metricRaw: String?
    var hundredths: Int?
    var velocityLossMetricRaw: String?
    var velocityLossThresholdPct: Double?
    var velocityLossPct: Double?
    var isRetracted: Bool = false
    var failure: String?
    var recording: SetRecording?
    init(kind: FeedbackKind, at: Double) { kindRaw = kind.rawValue; self.at = at }
}

enum FeedbackKind: String, Codable, Sendable { case velocity, velocityLossReached, lockLost, reacquired, askEndSet, autoStop }

@Model
final class LoadVelocityRecord {
    var id: UUID = UUID()
    var exerciseKey: String = ""
    var exerciseID: String = ""
    var metricRaw: String = VelocityMetric.mpv.rawValue
    var computedAt: Date = Date()
    var catalogVersion: String = ExerciseCatalog.version
    var payload: Data?
    var session: WorkoutSession?
    init(exerciseKey: String, exerciseID: String, result: LoadVelocityResult) {
        self.exerciseKey = exerciseKey
        self.exerciseID = exerciseID
        metricRaw = result.metric.rawValue
        payload = Payload.encode(result)
    }
    var result: LoadVelocityResult? { Payload.decode(LoadVelocityResult.self, payload) }
}

@Model
final class MediaAsset {
    var id: UUID = UUID()
    var originDeviceID: String = ""
    var isImported: Bool = false
    var kindRaw: String = "barbell"
    var durationS: Double = 0
    var pixelWidth: Double = 0
    var pixelHeight: Double = 0
    var turnRaw: Int = 0
    var timescale: Int = 0
    var originTick: Int64 = 0
    var timingPayload: Data?
    var createdAt: Date = Date()
    init(isImported: Bool, kind: String) { self.isImported = isImported; kindRaw = kind }
    var turn: QuarterTurn { QuarterTurn(rawValue: turnRaw) ?? .none }
    var timing: MediaTimingReport? { Payload.decode(MediaTimingReport.self, timingPayload) }
    var displaySize: Vector2 { turn.displaySize(encoded: Vector2(pixelWidth, pixelHeight)) }
}

@Model
final class AssessmentRecord {
    var id: UUID = UUID()
    var ownerKey: String = "profile/main"
    var protocolRaw: String = JumpProtocol.cmj.rawValue
    var protocolVersion: String = JumpProtocol.version
    var date: Date = Date()
    var timeZoneID: String = TimeZone.current.identifier
    var bodyMassKg: Double?
    var heightM: Double?
    var legLengthM: Double?
    var squatStartHeightM: Double?
    var primaryScore: Double?
    var mean: Double?
    var validCount: Int = 0
    var unit: String = "m"
    var isDraft: Bool = true
    var isManuallyEdited: Bool = false
    var isTombstoned: Bool = false
    var updatedAt: Date = Date()
    @Relationship(deleteRule: .nullify, inverse: \AssessmentTrial.assessment) var trials: [AssessmentTrial]?
    init(kind: JumpProtocol) { protocolRaw = kind.rawValue; unit = kind.primaryUnit }
    var kind: JumpProtocol { JumpProtocol(rawValue: protocolRaw) ?? .cmj }
    var orderedTrials: [AssessmentTrial] { (trials ?? []).sorted { $0.index < $1.index } }
}

@Model
final class AssessmentTrial {
    var id: UUID = UUID()
    var index: Int = 0
    var trialPayload: Data?
    var resultPayload: Data?
    var assessment: AssessmentRecord?
    init(index: Int, trial: JumpTrial, result: JumpResult) {
        id = trial.id
        self.index = index
        trialPayload = Payload.encode(trial)
        resultPayload = Payload.encode(result)
    }
    var trial: JumpTrial? { Payload.decode(JumpTrial.self, trialPayload) }
    var result: JumpResult? { Payload.decode(JumpResult.self, resultPayload) }
}

/// 人工修改前的快照。原始轨迹不随编辑覆盖。
@Model
final class RevisionRecord {
    var id: UUID = UUID()
    var aggregateID: UUID = UUID()
    var parentID: UUID?
    var deviceID: String = ""
    var reason: String = ""
    var createdAt: Date = Date()
    var snapshot: Data?
    init(aggregateID: UUID, parentID: UUID?, reason: String, snapshot: Data?) {
        self.aggregateID = aggregateID
        self.parentID = parentID
        self.reason = reason
        self.snapshot = snapshot
    }
}

// MARK: 仅本机

@Model
final class LocalMediaFile {
    var id: UUID = UUID()
    var assetID: UUID = UUID()
    /// 相对媒体目录的文件名。
    var fileName: String = ""
    var byteCount: Int64 = 0
    /// writing、ready、unavailable、cleaned。
    var stateRaw: String = MediaFileState.writing.rawValue
    var isTrimmed: Bool = false
    /// 轨迹时间为零时对应的播放器秒数。裁剪后的副本为负值。
    var playbackOffset: Double = 0
    var createdAt: Date = Date()
    init(assetID: UUID, fileName: String) { self.assetID = assetID; self.fileName = fileName }
    var state: MediaFileState {
        get { MediaFileState(rawValue: stateRaw) ?? .unavailable }
        set { stateRaw = newValue.rawValue }
    }
}

enum MediaFileState: String, Codable, Sendable { case writing, ready, unavailable, cleaned }

@Model
final class LocalAudioTrace {
    var id: UUID = UUID()
    var at: Date = Date()
    var route: String = ""
    var requestToActiveMs: Double?
    var requestToRenderMs: Double?
    var settleToRequestMs: Double?
    var note: String = ""
    init(route: String) { self.route = route }
}
