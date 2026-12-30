import Foundation
import SportKernel
import SwiftData

/// 训练、曲线和纪录的读写。所有派生值都从有效单次重算，不在别处另存一份真值。
@MainActor
struct WorkoutStore {
    let context: ModelContext

    // MARK: 初始数据

    func seedIfNeeded() {
        if ((try? context.fetchCount(FetchDescriptor<UserProfile>())) ?? 0) == 0 { context.insert(UserProfile()) }
        let known = Set(((try? context.fetch(FetchDescriptor<ExerciseRecord>())) ?? []).map(\.exerciseID))
        for (i, d) in ExerciseCatalog.builtIn.enumerated() where !known.contains(d.id) { context.insert(ExerciseRecord(definition: d, sortIndex: i)) }
        try? context.save()
    }

    var profile: UserProfile {
        if let p = try? context.fetch(FetchDescriptor<UserProfile>()).first { return p }
        let p = UserProfile()
        context.insert(p)
        return p
    }

    func exercise(id: String) -> ExerciseRecord? {
        try? context.fetch(FetchDescriptor<ExerciseRecord>(predicate: #Predicate { $0.exerciseID == id })).first
    }

    /// 不晚于指定时刻的最近一次体重。
    func bodyMass(on date: Date) -> BodyMeasurement? {
        var q = FetchDescriptor<BodyMeasurement>(predicate: #Predicate { !$0.isTombstoned && $0.measuredAt <= date }, sortBy: [SortDescriptor(\.measuredAt, order: .reverse)])
        q.fetchLimit = 1
        return try? context.fetch(q).first
    }

    // MARK: 训练

    func startSession() -> WorkoutSession {
        let s = WorkoutSession(startedAt: Date(), bodyMassKg: bodyMass(on: Date())?.massKg)
        context.insert(s)
        try? context.save()
        return s
    }

    func add(_ exercise: ExerciseRecord, to session: WorkoutSession) -> WorkoutExercise {
        let e = WorkoutExercise(position: (session.orderedExercises.last?.position ?? -1) + 1, exercise: exercise)
        context.insert(e)
        e.session = session
        try? context.save()
        return e
    }

    func newSet(in exercise: WorkoutExercise, load: Load) -> WorkoutSet {
        let s = WorkoutSet(position: (exercise.orderedSets.last?.position ?? -1) + 1, load: load)
        context.insert(s)
        s.exercise = exercise
        return s
    }

    /// 手动日志：N 次生成 N 条无速度记录。
    func log(reps count: Int, in set: WorkoutSet) {
        replaceReps(of: set, with: (0..<max(count, 0)).map { _ in RepResult(source: .log, status: .countOnly) })
        set.isConfirmed = true
        set.completedAt = Date()
        finishEditing(set)
    }

    func replaceReps(of set: WorkoutSet, with results: [RepResult]) {
        let old = Dictionary(uniqueKeysWithValues: (set.reps ?? []).map { ($0.id, $0) })
        var kept: [RepMetric] = []
        for (i, r) in results.enumerated() {
            if let m = old[r.id] {
                m.index = i
                m.result = r
                kept.append(m)
            } else {
                let m = RepMetric(index: i, result: r)
                context.insert(m)
                kept.append(m)
            }
        }
        let ids = Set(results.map(\.id))
        for m in set.reps ?? [] where !ids.contains(m.id) { context.delete(m) }
        set.reps = kept
    }

    /// 保存前留一份旧版本，再重建受影响的曲线。
    func finishEditing(_ set: WorkoutSet, reason: String? = nil, previous: [RepResult]? = nil) {
        if let reason {
            context.insert(RevisionRecord(aggregateID: set.id, parentID: set.revisionID, reason: reason, snapshot: previous.flatMap { Payload.encode($0) }))
            set.revisionID = UUID()
            set.isManuallyEdited = true
        }
        set.updatedAt = Date()
        if let e = set.exercise, let s = e.session { rebuildProfiles(exerciseKey: e.exerciseKey, exerciseID: e.exerciseID, in: s) }
        try? context.save()
    }

    func remove(_ set: WorkoutSet) {
        set.isTombstoned = true
        finishEditing(set, reason: "删除整组", previous: set.results)
    }

    // MARK: 曲线与估值

    func profileSets(exerciseKey: String, in session: WorkoutSession) -> [ProfileSet] {
        session.orderedExercises.filter { $0.exerciseKey == exerciseKey }.flatMap(\.orderedSets).sorted { $0.completedAt < $1.completedAt }.map { s in
            ProfileSet(id: s.id, load: s.load, isConfirmed: s.isConfirmed, isSuccessful: s.isSuccessful && s.summary.countedReps > 0, isWarmup: s.isWarmup,
                       isMaximalIntent: s.isMaximalIntent, includeInProfile: s.includeInLVP && !s.isEngineeringOnly,
                       reps: s.results.filter(\.hasUsableVelocity).map { ProfileRep(id: $0.id, mcv: $0.velocity(.mcv), mpv: $0.velocity(.mpv)) })
        }
    }

    func rebuildProfiles(exerciseKey: String, exerciseID: String, in session: WorkoutSession) {
        guard let e = exercise(id: exerciseID), e.order != .olympic else { return }
        let sets = profileSets(exerciseKey: exerciseKey, in: session)
        for metric in VelocityMetric.allCases {
            let mvt = MVTResolver.resolve(metric: metric, personal: e.personalMVTs, reference: e.catalog?.reference(metric))
            let r = LoadVelocityEngine(metric: metric, slopeRange: min(e.slopeLow, e.slopeHigh)...max(e.slopeLow, e.slopeHigh)).evaluate(sets, mvt: mvt)
            let existing = (session.profiles ?? []).first { $0.exerciseKey == exerciseKey && $0.metricRaw == metric.rawValue }
            if r.rejection == .noEligibleSets {
                if let existing { context.delete(existing) }
                continue
            }
            if let existing {
                existing.payload = Payload.encode(r)
                existing.computedAt = Date()
            } else {
                let n = LoadVelocityRecord(exerciseKey: exerciseKey, exerciseID: exerciseID, result: r)
                context.insert(n)
                n.session = session
            }
        }
    }

    /// 最近一次仍有效的估值，附日期。
    func latestEstimate(exerciseKey: String, metric: VelocityMetric) -> (estimate: ProfileEstimate, date: Date)? {
        let raw = metric.rawValue
        let q = FetchDescriptor<LoadVelocityRecord>(predicate: #Predicate { $0.exerciseKey == exerciseKey && $0.metricRaw == raw }, sortBy: [SortDescriptor(\.computedAt, order: .reverse)])
        for r in (try? context.fetch(q)) ?? [] {
            if let e = r.result?.estimate, let s = r.session, !s.isTombstoned { return (e, s.startedAt) }
        }
        return nil
    }

    private func sets(exerciseKey: String) -> [WorkoutSet] {
        let q = FetchDescriptor<WorkoutSet>(predicate: #Predicate { !$0.isTombstoned && $0.isConfirmed }, sortBy: [SortDescriptor(\.completedAt, order: .reverse)])
        return ((try? context.fetch(q)) ?? []).filter { !$0.isEngineeringOnly && $0.exercise?.exerciseKey == exerciseKey && $0.exercise?.isTombstoned == false && $0.exercise?.session?.isTombstoned == false }
    }

    func historyROM(exerciseKey: String) -> Double? {
        var roms: [Double] = []
        for s in sets(exerciseKey: exerciseKey) {
            roms += s.results.reversed().filter(\.hasUsableVelocity).compactMap { $0.settlement?.rom }
            if roms.count >= 20 { break }
        }
        return History.medianROM(roms)
    }

    func records(exerciseKey: String) -> StrengthRecords {
        let entries = sets(exerciseKey: exerciseKey).map { s in
            StrengthEntry(setID: s.id, exerciseKey: exerciseKey, date: s.completedAt, load: s.load, isConfirmed: true, isSuccessful: s.isSuccessful, repCount: s.summary.countedReps,
                          mpv: s.results.compactMap { r in r.velocity(.mpv).map { (repID: r.id, value: $0) } })
        }
        let raw = VelocityMetric.mpv.rawValue
        let q = FetchDescriptor<LoadVelocityRecord>(predicate: #Predicate { $0.exerciseKey == exerciseKey && $0.metricRaw == raw })
        let estimates = ((try? context.fetch(q)) ?? []).compactMap { r -> EstimateEntry? in
            guard let s = r.session, !s.isTombstoned, let e = r.result?.estimate, e.canSetRecord else { return nil }
            return EstimateEntry(profileID: r.id, exerciseKey: exerciseKey, date: s.startedAt, kg: e.highKg, grade: e.grade)
        }
        return StrengthRecords.compute(exerciseKey: exerciseKey, sets: entries, estimates: estimates)
    }

    /// 可作为个人 MVT 来源的单次最大重量试举：已确认、成功、只有一次、速度有效。
    func maximalSingles(exerciseKey: String) -> [(set: WorkoutSet, rep: RepResult)] {
        sets(exerciseKey: exerciseKey).compactMap { s in
            guard s.isSuccessful, !s.isWarmup, s.summary.countedReps == 1, let r = s.results.first(where: \.hasUsableVelocity) else { return nil }
            return (s, r)
        }
    }

    /// 个人 MVT 变更只影响之后的新评估，不回改历史。
    func addPersonalMVT(_ record: PersonalMVTRecord, to exercise: ExerciseRecord) {
        exercise.personalMVTs.append(record)
        exercise.updatedAt = Date()
        try? context.save()
    }

    // MARK: 录制

    func recording(id: UUID) -> SetRecording? {
        try? context.fetch(FetchDescriptor<SetRecording>(predicate: #Predicate { $0.id == id })).first
    }

    func trace(of recording: SetRecording) throws -> [TrackSample] {
        try (recording.chunks ?? []).sorted { $0.sequence < $1.sequence }.flatMap { c -> [TrackSample] in
            guard let d = c.packed else { return [] }
            return try TraceCompression.unpack(d)
        }
    }

    func asset(id: UUID?) -> MediaAsset? {
        guard let id else { return nil }
        return try? context.fetch(FetchDescriptor<MediaAsset>(predicate: #Predicate { $0.id == id })).first
    }
}

/// 轨迹压缩。编码和校验在内核里，这里只套一层 LZFSE。
enum TraceCompression {
    static func pack(_ samples: [TrackSample]) throws -> Data {
        try (TracePacking.encode(samples) as NSData).compressed(using: .lzfse) as Data
    }
    static func unpack(_ data: Data) throws -> [TrackSample] {
        try TracePacking.decode((data as NSData).decompressed(using: .lzfse) as Data)
    }
}
