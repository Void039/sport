import Foundation
import SportKernel
import SwiftData

/// 导出一个一致性快照：七张可关联的 CSV，不含任何本机路径。
@MainActor
struct Exporter {
    let context: ModelContext

    func export(to folder: URL) throws -> [URL] {
        var t = CSVSchema.emptyTables()
        let store = WorkoutStore(context: context)
        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.startedAt)])).filter { !$0.isTombstoned }
        for w in sessions {
            let sets = w.orderedExercises.flatMap(\.orderedSets).filter(\.isConfirmed)
            func volume(_ warm: Bool) -> Double { sets.filter { $0.isWarmup == warm && $0.isSuccessful }.reduce(0) { $0 + $1.load.kilograms * Double($1.summary.countedReps) } }
            t[0].append([.opt(w.id), .date(w.startedAt), .opt(w.endedAt), .text(w.timeZoneID), .opt(w.bodyMassKg), .number(volume(false)), .number(volume(true)), .text(w.notes), note])
            for e in w.orderedExercises { for s in e.orderedSets where s.isConfirmed { try appendSet(s, e, w, store, &t) } }
            for p in w.profiles ?? [] { if let r = p.result { appendProfile(p, r, w, &t) } }
        }
        for a in try context.fetch(FetchDescriptor<AssessmentRecord>(sortBy: [SortDescriptor(\.date)])) where !a.isTombstoned && !a.isDraft { appendAssessment(a, &t) }
        for b in try context.fetch(FetchDescriptor<BodyMeasurement>(sortBy: [SortDescriptor(\.measuredAt)])) where !b.isTombstoned {
            t[5].append([.opt(b.id), .date(b.measuredAt), .text(b.timeZoneID), .number(b.massKg), .text(b.notes)])
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try t.map { x in
            let u = folder.appending(path: x.name)
            try x.encoded().write(to: u, options: .atomic)
            return u
        }
    }

    private var note: CSVValue { .text(CSVSchema.accuracyNote) }

    private func appendSet(_ s: WorkoutSet, _ e: WorkoutExercise, _ w: WorkoutSession, _ store: WorkoutStore, _ t: inout [CSVTable]) throws {
        let sum = s.summary, r = s.recording
        let p = (w.profiles ?? []).first { $0.exerciseKey == e.exerciseKey && $0.metricRaw == s.velocityMetricRaw }
        let used = p?.result?.points.contains { $0.setID == s.id } == true
        t[1].append([.opt(s.id), .opt(w.id), .opt(e.id), .text(e.exerciseID), .text(e.nameSnapshot), .text(e.orderRaw), .int(Int64(s.position + 1)), .number(s.load.kilograms),
                     .int(Int64(sum.countedReps)), .flag(s.isWarmup), .flag(s.isMaximalIntent), .flag(s.isSuccessful), .opt(s.rpe), .opt(s.rir), .flag(s.includeInLVP),
                     .text(s.velocityMetricRaw), .text(s.velocityLossMetricRaw), .opt(s.targetVelocityLossPct), .opt(sum.lastVelocityLoss), .opt(sum.maximumVelocityLoss),
                     used ? .opt(p?.id) : .empty, used ? .opt(p?.result?.estimate?.grade.rawValue) : .empty, used ? .opt(p?.result?.rejection?.rawValue) : .empty,
                     .opt(r?.id), .opt(r?.mediaAssetID), .opt(r?.sourceTimescale), .opt(r?.trimStartTick), .opt(r?.trimEndTick), .flag(s.isManuallyEdited), .opt(s.revisionID), note])
        // 起止刻度需要原始轨迹；轨迹缺失时相应列留空。
        let samples = try r.map { try store.trace(of: $0) } ?? [], ticks = samples.map(\.time.tick), scale = samples.first?.time.timescale ?? 1
        func anchor(_ x: Double?) -> [CSVValue] {
            guard let x, !ticks.isEmpty else { return [.empty, .empty, .empty] }
            let a = EventAnchor(seconds: x, ticks: ticks, timescale: scale)
            return [.int(a.lowerTick), .int(a.upperTick), .number(a.fraction)]
        }
        let retracted = Set((r?.feedback ?? []).filter(\.isRetracted).compactMap(\.repID))
        for (m, loss) in zip(s.orderedReps.filter { $0.result != nil }, sum.velocityLosses) {
            guard let x = m.result else { continue }
            let st = x.settlement
            var row: [CSVValue] = [.opt(x.id), .opt(s.id), .opt(r?.id), .int(Int64(m.index + 1)), .text(x.source.rawValue), .text(x.status.rawValue), .opt(x.exclusion?.rawValue),
                                   .text(x.issues.map(\.rawValue).joined(separator: " ")), ticks.isEmpty ? .empty : .opt(x.movementStart.map { Int64(($0 * Double(scale)).rounded()) })]
            row += anchor(st?.start) + anchor(st?.end) + anchor(st?.propulsionEnd)
            row += [ticks.isEmpty ? .empty : .int(Int64(scale)), .opt(st?.mcv), .opt(st?.mpv), .opt(st?.mpvQuality.rawValue), .opt(st?.branch.rawValue), .opt(st?.minimumAcceleration),
                    .opt(st?.band), .opt(st?.positionNoise), .opt(st?.pcv), .opt(st?.rom), .opt(st?.duration), .opt(loss), .opt(m.announcedMetricRaw),
                    .opt(m.announcedHundredths.map { Double($0) / 100 }), .flag(retracted.contains(x.id)), .flag(x.isManuallyEdited), .text(x.algorithmVersion), note]
            t[2].append(row)
        }
    }

    private func appendProfile(_ p: LoadVelocityRecord, _ r: LoadVelocityResult, _ w: WorkoutSession, _ t: inout [CSVTable]) {
        let e = r.estimate, inside = r.points.map { "\($0.load.kilograms):\($0.velocity):\($0.repID.uuidString)" }.joined(separator: " ")
        let outside = r.excluded.map { "\($0.setID.uuidString):\($0.repID?.uuidString ?? ""):\($0.reason.rawValue)" }.joined(separator: " ")
        t[6].append([.opt(p.id), .opt(w.id), .text(p.exerciseID), .text(r.metric.rawValue), .text(inside), .text(outside), .opt(r.spanKg), .opt(e?.mvt.origin.rawValue),
                     .opt(e?.mvt.low), .opt(e?.mvt.high), .opt(e.map { $0.mvt.personalRecordCount }), .opt(r.line?.slope), .opt(r.line?.intercept), .opt(r.line?.r2),
                     .text(r.rawEstimatesKg.map { String($0) }.joined(separator: " ")), .opt(e.flatMap { $0.grade == .formal ? $0.highKg : nil }), .opt(e?.lowKg), .opt(e?.highKg),
                     .opt(e?.grade.rawValue), e.map { .flag($0.isLowClipped) } ?? .empty, .opt(r.rejection?.rawValue), .date(p.computedAt), .text(p.catalogVersion), .text(r.algorithmVersion), note])
    }

    private func appendAssessment(_ a: AssessmentRecord, _ t: inout [CSVTable]) {
        let boxes = Set(a.orderedTrials.compactMap { $0.trial?.boxHeight }).sorted().map { "boxHeightM=\($0)" }.joined(separator: " ")
        t[3].append([.opt(a.id), .date(a.date), .text(a.timeZoneID), .text(a.protocolRaw), .text(a.protocolVersion), .opt(a.bodyMassKg), .opt(a.heightM), .opt(a.legLengthM),
                     .opt(a.squatStartHeightM), .text(boxes), .opt(a.primaryScore), .text(a.unit), .opt(a.mean), .int(Int64(a.validCount)), .flag(a.isManuallyEdited), note])
        for m in a.orderedTrials {
            guard let x = m.trial, let r = m.result else { continue }
            func event(_ c: ContactEvent?) -> [CSVValue] { [.opt(c?.beforeTick), .opt(c?.afterTick), .opt(c?.seconds)] }
            var row: [CSVValue] = [.opt(x.id), .opt(a.id), .opt(x.assetID), .int(Int64(m.index + 1)), .opt((x.takeoff ?? x.landing ?? x.touchdown).map { Int64($0.timescale) }), .int(x.startTick), .int(x.endTick)]
            row += event(x.touchdown) + event(x.takeoff) + event(x.landing)
            row += [.number(x.extraLoad.kilograms), .opt(x.boxHeight), .empty, .flag(x.isIncluded), .opt(r.height), .opt(r.flightTime), .opt(r.contactTime), .opt(r.rsi), .flag(r.isValid),
                    .text(r.issues.map(\.rawValue).joined(separator: " ")), note]
            t[4].append(row)
        }
    }
}
