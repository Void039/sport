import XCTest
@testable import SportKernel

final class ProfileTests: XCTestCase {
    let engine = LoadVelocityEngine(metric: .mpv)
    func mvt(_ v: Double, count: Int = 2) -> MVTInput { MVTInput(metric: .mpv, low: v, high: v, origin: .personal, personalRecordCount: count) }
    func sets(_ rows: [(Double, Double?)]) -> [ProfileSet] {
        rows.map { ProfileSet(load: Load($0.0, .kg), reps: [ProfileRep(id: UUID(), mcv: $0.1, mpv: $0.1)]) }
    }
    func outcome(_ rows: [(Double, Double?)], _ m: MVTInput? = nil) -> Result<Double, ProfileRejection> {
        let r = engine.evaluate(sets(rows), mvt: m ?? mvt(0.25))
        return r.rejection.map { .failure($0) } ?? .success(r.estimate!.highKg)
    }
    func kg(_ rows: [(Double, Double?)], file: StaticString = #filePath, line: UInt = #line) -> Double {
        if case .success(let v) = outcome(rows) { return v }
        XCTFail("\(outcome(rows))", file: file, line: line)
        return .nan
    }

    func testSpanBoundaries() {
        for (lo, hi) in [(32.0, 40.0), (60, 75), (85, 100), (185, 200)] {
            let a = Load(lo, .kg), b = Load(hi, .kg)
            XCTAssertTrue(LoadVelocityEngine.spanIsEnough(minimum: a, maximum: b))
            XCTAssertFalse(LoadVelocityEngine.spanIsEnough(minimum: Load(grams: a.grams + 1), maximum: b))
        }
        XCTAssertEqual(Load(100, .lb), Load(grams: 45359))
        XCTAssertEqual(Load(100, .kg).text(in: .kg), "100 kg")
        XCTAssertEqual(Load(92.5, .kg).text(in: .kg), "92.5 kg")
        XCTAssertEqual(Load(225, .lb).text(in: .lb), "225 lb")
    }

    /// 验收计划 E07 固定用例。
    func testFixedCases() {
        let ok: [(Double, Double?)] = [(85, 0.65), (92.5, 0.575), (100, 0.50)]
        XCTAssertEqual(kg(ok), 125, accuracy: 1e-9)
        XCTAssertEqual(kg(ok + [(85, 0.62), (100, nil)]), 125, accuracy: 1e-9)
        XCTAssertEqual(kg([(32, 0.58), (36, 0.50), (40, 0.42)]), 48.5, accuracy: 1e-9)
        XCTAssertEqual(kg([(185, 0.65), (192.5, 0.575), (200, 0.50)]), 225, accuracy: 1e-9)
        let rejected: [([(Double, Double?)], ProfileRejection)] = [
            ([(60, 0.32), (80, 0.26), (100, 0.20)], .belowCompletedLoad),
            ([(60, 0.90), (80, 0.84), (100, 0.78)], .extrapolationLimit),
            ([(60, 0.75), (80, 0.65), (100, 0.55)], .extrapolationLimit),
            ([(80, 0.42), (90, 0.40), (100, 0.35)], .tooFewLoads),
            ([(60, 0.4), (80, 0.5), (100, 0.6)], .tooFewLoads),
            ([(86, 0.64), (93, 0.57), (100, 0.50)], .insufficientSpan),
            ([(10, 1.1), (20, 0.7), (30, 0.3)], .badSlope),
            ([(60, 1.15), (80, 0.55), (100, 0.51)], .poorFit),
            ([(92.5, 0.575), (100, 0.5)], .tooFewLoads)
        ]
        for (rows, reason) in rejected { XCTAssertEqual(outcome(rows), .failure(reason), "\(rows)") }
        XCTAssertEqual(engine.evaluate(sets(ok), mvt: nil).rejection, .missingMVT)
        XCTAssertNotNil(engine.evaluate(sets(ok), mvt: nil).line, "没有 MVT 时仍显示曲线")
        XCTAssertEqual(engine.evaluate(sets(ok), mvt: MVTInput(metric: .mcv, low: 0.25, high: 0.25, origin: .personal)).rejection, .missingMVT)
        XCTAssertEqual(engine.evaluate([], mvt: mvt(0.25)).rejection, .noEligibleSets)
        // 只记日志的更重一组也参与下限检查。
        var logged = sets(ok); logged.append(ProfileSet(load: Load(130, .kg), reps: []))
        XCTAssertEqual(engine.evaluate(logged, mvt: mvt(0.25)).rejection, .belowCompletedLoad)
        // 原始外推值未截断。
        XCTAssertEqual(engine.evaluate(sets([(60, 0.90), (80, 0.84), (100, 0.78)]), mvt: mvt(0.25)).rawEstimatesKg[0], 830.0 / 3, accuracy: 1e-6)
    }

    func testEligibility() {
        var s = sets([(85, 0.65), (92.5, 0.575), (100, 0.50), (60, 0.90), (70, 0.80)])
        s[3].isWarmup = true
        s[4].isWarmup = true; s[4].isMaximalIntent = true
        let r = engine.evaluate(s, mvt: mvt(0.25))
        XCTAssertEqual(r.points.map(\.load.kilograms), [100, 92.5, 85, 70])
        XCTAssertEqual(r.excluded.map(\.reason), [.warmupNotMaximal])
        // MPV 不确定的单次不进 MPV 拟合，但可进 MCV。
        let u = [ProfileSet(load: Load(85, .kg), reps: [ProfileRep(id: UUID(), mcv: 0.6, mpv: nil)])]
        XCTAssertEqual(engine.evaluate(u, mvt: nil).excluded.map(\.reason), [.mpvUncertain])
        XCTAssertEqual(LoadVelocityEngine(metric: .mcv).evaluate(u, mvt: nil).points.count, 1)
    }

    func testReferenceRangeAndPersonalRecords() {
        let ok = sets([(85, 0.65), (92.5, 0.575), (100, 0.50)]), squat = ExerciseCatalog.definition(id: "back-squat")!
        let ref = MVTResolver.resolve(metric: .mpv, personal: [], reference: squat.referenceMPV)
        let a = engine.evaluate(ok, mvt: ref).estimate!
        XCTAssertEqual(a.lowKg, 118, accuracy: 1e-9); XCTAssertEqual(a.highKg, 126, accuracy: 1e-9)
        XCTAssertEqual(a.grade, .reference); XCTAssertFalse(a.canSetRecord); XCTAssertTrue(a.isRange)

        func record(_ v: Double, _ day: String, app: Bool = true) -> PersonalMVTRecord {
            PersonalMVTRecord(metric: .mpv, value: v, day: day, sourceRepID: app ? UUID() : nil, manualSource: app ? nil : "拉线设备")
        }
        let once = MVTResolver.resolve(metric: .mpv, personal: [record(0.25, "2026-12-01")], reference: squat.referenceMPV)!
        XCTAssertEqual(once.grade, .reference)
        let sameDay = MVTResolver.resolve(metric: .mpv, personal: [record(0.25, "2026-12-01"), record(0.27, "2026-12-01")], reference: nil)!
        XCTAssertEqual(sameDay.grade, .reference, "同一天只计一条")
        let twice = MVTResolver.resolve(metric: .mpv, personal: [record(0.25, "2026-12-01"), record(0.27, "2026-12-08")], reference: nil)!
        let f = engine.evaluate(ok, mvt: twice).estimate!
        XCTAssertEqual(f.highKg, 124, accuracy: 1e-9); XCTAssertEqual(f.grade, .formal); XCTAssertTrue(f.canSetRecord)
        let manual = MVTResolver.resolve(metric: .mpv, personal: [record(0.25, "2026-12-01", app: false), record(0.27, "2026-12-08", app: false)], reference: nil)!
        XCTAssertEqual(manual.grade, .reference, "其他设备的数值不能用于正式估值")
        XCTAssertNil(MVTResolver.resolve(metric: .mcv, personal: [record(0.25, "2026-12-01")], reference: nil), "口径不同不得混用")

        // 下限低于已完成负荷时取已完成负荷；上限也低于时拒绝。
        let dl = MVTResolver.resolve(metric: .mpv, personal: [], reference: ExerciseCatalog.definition(id: "deadlift")!.referenceMPV)
        let c = engine.evaluate(sets([(80, 0.52), (90, 0.42), (100, 0.32)]), mvt: dl).estimate!
        XCTAssertEqual(c.lowKg, 100, accuracy: 1e-9); XCTAssertEqual(c.highKg, 108, accuracy: 1e-9); XCTAssertTrue(c.isLowClipped)
        XCTAssertEqual(engine.evaluate(sets([(80, 0.42), (90, 0.32), (100, 0.22)]), mvt: dl).rejection, .belowCompletedLoad)
    }

    func testNoiseYield() {
        func rate(_ loads: [Double]) -> Double {
            var rng = TestRandom(9), ok = 0
            for _ in 0..<3000 {
                let rows = loads.map { L -> (Double, Double?) in (L, 1.39 - 0.008 * L + (0..<3).map { _ in 0.04 * rng.gauss() }.max()!) }
                if case .success = outcome(rows) { ok += 1 }
            }
            return Double(ok) / 3000
        }
        XCTAssertLessThan(rate([85, 90, 95, 100]), 0.6)
        XCTAssertGreaterThanOrEqual(rate([70, 80, 90, 100]), 0.8)
        XCTAssertTrue(engine.evaluate(sets([(85, 0.65), (92.5, 0.575), (100, 0.50)]), mvt: nil).suggestsLighterLoad)
        XCTAssertFalse(engine.evaluate(sets([(70, 0.8), (85, 0.65), (100, 0.50)]), mvt: nil).suggestsLighterLoad)
    }

    func testCatalog() {
        XCTAssertEqual(ExerciseCatalog.builtIn.count, 15)
        XCTAssertEqual(Set(ExerciseCatalog.builtIn.map(\.id)).count, 15)
        XCTAssertEqual(ExerciseCatalog.builtIn.filter { $0.referenceMPV != nil }.map(\.name), ["颈后深蹲", "平板卧推", "传统硬拉", "坐姿推举", "俯卧划船"])
        XCTAssertEqual(ExerciseCatalog.builtIn.filter { $0.order == .olympic }.count, 2)
        for e in ExerciseCatalog.builtIn { if let r = e.referenceMPV { XCTAssertTrue(r.sources.allSatisfy { $0.url.hasPrefix("https://") }) } }
    }

    func testRecords() {
        let d = { (n: Double) in Date(timeIntervalSince1970: n * 86400) }
        func s(_ day: Double, _ kg: Double, ok: Bool = true, mpv: [Double] = []) -> StrengthEntry {
            StrengthEntry(setID: UUID(), exerciseKey: "a", date: d(day), load: Load(kg, .kg), isConfirmed: true, isSuccessful: ok, repCount: 1, mpv: mpv.map { (UUID(), $0) })
        }
        let sets = [s(1, 100, mpv: [0.5]), s(2, 120), s(3, 130, ok: false), s(4, 120), s(5, 100, mpv: [0.55, 0.52]), s(6, 100, mpv: [0.55])]
        let est = [EstimateEntry(profileID: UUID(), exerciseKey: "a", date: d(1), kg: 140, grade: .formal),
                   EstimateEntry(profileID: UUID(), exerciseKey: "a", date: d(2), kg: 160, grade: .reference),
                   EstimateEntry(profileID: UUID(), exerciseKey: "b", date: d(2), kg: 200, grade: .formal)]
        let r = StrengthRecords.compute(exerciseKey: "a", sets: sets, estimates: est)
        XCTAssertEqual(r.bestEstimate?.value, 140, "参考估值不刷新纪录")
        XCTAssertEqual(r.heaviestLoad?.value, 120); XCTAssertEqual(r.heaviestLoad?.date, d(2), "并列保留最早")
        XCTAssertEqual(r.fastestByLoad[Load(100, .kg)]?.value, 0.55); XCTAssertEqual(r.fastestByLoad[Load(100, .kg)]?.date, d(5))
        let after = StrengthRecords.compute(exerciseKey: "a", sets: [sets[0], sets[3]], estimates: [])
        XCTAssertNil(after.bestEstimate); XCTAssertEqual(after.heaviestLoad?.date, d(4))
    }
}
