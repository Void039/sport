import XCTest
@testable import SportKernel

final class JumpAndDataTests: XCTestCase {
    func timeline(_ n: Int, scale: Int32 = 240, step: Int64 = 1, origin: Int64 = 0) -> Timeline {
        try! Timeline(presentationTimes: (0..<n).map { SampleTime(tick: origin + Int64($0) * step, timescale: scale) })
    }

    func testDropJumpReferenceNumbers() {
        let tl = timeline(600), media = MediaTimingReport(timeline: tl, hasTimeRemap: false)
        XCTAssertEqual(media.verdict, .highSpeed)
        func dj(_ td: Int, _ to: Int, _ ld: Int) -> JumpResult {
            let t = JumpTrial(assetID: UUID(), startTick: 0, endTick: 599, touchdown: ContactEvent(afterFrame: td, timeline: tl), takeoff: ContactEvent(afterFrame: to, timeline: tl),
                              landing: ContactEvent(afterFrame: ld, timeline: tl), boxHeight: 0.3)
            return JumpEngine(.dj).evaluate(t, media: media)
        }
        XCTAssertEqual(dj(100, 136, 256).rsi!, 2.04305208333, accuracy: 1e-9)
        XCTAssertEqual(dj(100, 137, 256).rsi!, 1.95484192919, accuracy: 1e-9)
        XCTAssertEqual(dj(136, 136, 256).issues, [.wrongOrder])
        XCTAssertEqual(dj(300, 136, 256).issues, [.wrongOrder])
        XCTAssertTrue(dj(100, 136, 256).isValid)
    }

    func testCountermovementLeavesContactEmpty() {
        let tl = timeline(600), media = MediaTimingReport(timeline: tl, hasTimeRemap: false)
        let t = JumpTrial(assetID: UUID(), startTick: 0, endTick: 400, takeoff: ContactEvent(afterFrame: 136, timeline: tl), landing: ContactEvent(afterFrame: 256, timeline: tl))
        let r = JumpEngine(.cmj).evaluate(t, media: media)
        XCTAssertNil(r.contactTime); XCTAssertNil(r.rsi)
        XCTAssertEqual(r.height!, 0.3064578, accuracy: 1e-6)
        var missingBox = t; missingBox.touchdown = ContactEvent(afterFrame: 100, timeline: tl)
        XCTAssertEqual(JumpEngine(.dj).evaluate(missingBox, media: media).issues, [.missingBoxHeight])
        var outside = t; outside.endTick = 200
        XCTAssertEqual(JumpEngine(.cmj).evaluate(outside, media: media).issues, [.outsideInterval])
    }

    /// 60 fps、变速导出和来源不明的素材可以标记，但不能算正式成绩。
    func testOnlyVerifiedHighSpeedMediaScores() {
        func result(scale: Int32, step: Int64 = 1, remap: Bool, drop: Bool = false) -> JumpResult {
            let tl = timeline(400, scale: scale, step: step), n = Int(scale) / Int(step)
            let t = JumpTrial(assetID: nil, startTick: 0, endTick: tl.ticks.last!, takeoff: ContactEvent(afterFrame: n / 4, timeline: tl), landing: ContactEvent(afterFrame: n * 3 / 4, timeline: tl))
            return JumpEngine(.cmj).evaluate(t, media: drop ? nil : MediaTimingReport(timeline: tl, hasTimeRemap: remap))
        }
        XCTAssertTrue(result(scale: 240, remap: false).isValid)
        XCTAssertTrue(result(scale: 240_000, step: 1001, remap: false).isValid)
        XCTAssertEqual(result(scale: 60, remap: false).issues, [.sourceNotHighSpeed])
        XCTAssertEqual(result(scale: 240, remap: true).issues, [.sourceNotHighSpeed])
        XCTAssertEqual(result(scale: 240, remap: false, drop: true).issues, [.sourceNotHighSpeed])
        let e = JumpEngine(.cmj), slow = result(scale: 60, remap: false)
        XCTAssertNil(e.summarize([(JumpTrial(assetID: nil, startTick: 0, endTick: 1), slow)]).primaryScore)
    }

    func testLowFrameRateAndGapsAreNotFormal() {
        let slow = MediaTimingReport(timeline: timeline(100, scale: 30), hasTimeRemap: false)
        XCTAssertEqual(slow.verdict, .timeUnverified)
        XCTAssertEqual(MediaTimingReport(timeline: timeline(100, scale: 60), hasTimeRemap: false).verdict, .barbellOnly)
        XCTAssertEqual(MediaTimingReport(timeline: timeline(100, scale: 240000, step: 1001), hasTimeRemap: false).verdict, .highSpeed)
        XCTAssertEqual(MediaTimingReport(timeline: timeline(100), hasTimeRemap: true).verdict, .timeUnverified)
        // 离地附近丢一帧。
        let ticks = (0..<600).filter { $0 != 135 }.map { SampleTime(tick: Int64($0), timescale: 240) }
        let tl = try! Timeline(presentationTimes: ticks), media = MediaTimingReport(timeline: tl, hasTimeRemap: false)
        XCTAssertEqual(media.gapFrames, [135])
        let t = JumpTrial(assetID: UUID(), startTick: 0, endTick: 500, takeoff: ContactEvent(afterFrame: 135, timeline: tl), landing: ContactEvent(afterFrame: 255, timeline: tl))
        XCTAssertEqual(JumpEngine(.cmj).evaluate(t, media: media).issues, [.samplingGap])
    }

    func testSharedAssetAndSummary() {
        let asset = UUID(), tl = timeline(1500), media = MediaTimingReport(timeline: tl, hasTimeRemap: false)
        func trial(_ s: Int, _ flight: Int) -> JumpTrial {
            JumpTrial(assetID: asset, startTick: Int64(s), endTick: Int64(s + 400), takeoff: ContactEvent(afterFrame: s + 100, timeline: tl), landing: ContactEvent(afterFrame: s + 100 + flight, timeline: tl))
        }
        var trials = [trial(0, 120), trial(400, 126), trial(800, 126)]
        XCTAssertFalse(trials[0].overlaps(trials[1]), "首尾相接不算重叠")
        XCTAssertTrue(trials[0].overlaps(trial(399, 100)))
        let e = JumpEngine(.cmj)
        func summary() -> JumpSummary { e.summarize(trials.map { ($0, e.evaluate($0, media: media)) }) }
        XCTAssertEqual(summary().validCount, 3); XCTAssertEqual(summary().bestTrialID, trials[1].id, "同分取较早者")
        trials.remove(at: 1)
        XCTAssertEqual(summary().validCount, 2); XCTAssertEqual(summary().bestTrialID, trials[1].id)
        for i in trials.indices { trials[i].isIncluded = false }
        XCTAssertEqual(summary(), JumpSummary(validCount: 0, primaryScore: nil, mean: nil, bestTrialID: nil, unit: "m"))
    }

    func testTimeline() throws {
        // 非零起点、乱序、重复、混合时基。
        let t = try Timeline(presentationTimes: [SampleTime(tick: 262144 * 600 + 20, timescale: 600), SampleTime(tick: 262144 * 600, timescale: 600),
                                                 SampleTime(tick: 262144 * 600 + 10, timescale: 600), SampleTime(tick: 262144 * 600 + 10, timescale: 600)])
        XCTAssertEqual(t.ticks, [0, 10, 20]); XCTAssertEqual(t.droppedDuplicates, 1)
        let m = try Timeline(presentationTimes: [SampleTime(tick: 0, timescale: 600), SampleTime(tick: 1001, timescale: 60000)])
        XCTAssertEqual(m.timescale, 60000); XCTAssertEqual(m.ticks, [0, 1001])
        XCTAssertThrowsError(try Timeline(presentationTimes: []))
        XCTAssertEqual(SampleTime(tick: 1, timescale: 60), SampleTime(tick: 10, timescale: 600))
        XCTAssertEqual(SampleTime(tick: 1, timescale: 60).hashValue, SampleTime(tick: 10, timescale: 600).hashValue)
        XCTAssertLessThan(SampleTime(tick: 1001, timescale: 60000), SampleTime(tick: 1, timescale: 59))
        let a = EventAnchor(seconds: 0.025, ticks: [0, 10, 20], timescale: 600)
        XCTAssertEqual(a.lowerTick, 10); XCTAssertEqual(a.upperTick, 20); XCTAssertEqual(a.fraction, 0.5, accuracy: 1e-12); XCTAssertEqual(a.seconds, 0.025, accuracy: 1e-12)
    }

    func testTraceRoundTripAndCorruption() throws {
        var s = Script(); s.hold(0.5); s.lift(peak: 0.9); s.hold(0.5)
        let samples = Synthetic.samples(s.motion(), noise: 0.0003, drop: { $0 % 17 == 5 })
        let data = try TracePacking.encode(samples), back = try TracePacking.decode(data)
        XCTAssertEqual(back.count, samples.count)
        for (a, b) in zip(samples, back) {
            XCTAssertEqual(a.time, b.time); XCTAssertEqual(a.state, b.state); XCTAssertEqual(a.flags, b.flags)
            XCTAssertEqual(a.y == nil, b.y == nil)
            if let p = a.y, let q = b.y { XCTAssertEqual(p, q, accuracy: 1e-6) }
        }
        var bad = data; bad[40] ^= 1
        XCTAssertThrowsError(try TracePacking.decode(bad)) { XCTAssertEqual($0 as? TraceError, .checksumMismatch) }
        XCTAssertThrowsError(try TracePacking.decode(data.prefix(60)))
        XCTAssertEqual(try TracePacking.decode(TracePacking.encode([])).count, 0)
        XCTAssertEqual(TracePacking.crc32(Data("123456789".utf8)), 0xCBF4_3926)
    }

    func testReplayFromStoredTraceKeepsAnnouncedValues() throws {
        var s = Script(); s.hold(1)
        for p in [1.1, 0.9, 0.7] { s.half(1, distance: -0.45); s.lift(peak: p); s.hold(0.6) }
        let samples = Synthetic.samples(s.motion(), noise: 0.0003), setup = SetConfiguration(order: .eccentricFirst)
        let (_, live) = Synthetic.run(samples, setup)
        let (_, replay) = Synthetic.run(try TracePacking.decode(TracePacking.encode(samples)), setup)
        XCTAssertEqual(live.spoken, replay.spoken, "Float32 存盘后重放，播报值不变")
    }

    func testRecutRecoversDeletedAndMissedReps() {
        var s = Script(); s.hold(1); var starts: [Double] = []
        for p in [1.0, 0.95, 0.9, 0.85, 0.8] { starts.append(s.duration); s.half(1, distance: -0.45); s.lift(peak: p); s.hold(0.6) }
        s.hold(0.5)
        let samples = Synthetic.samples(s.motion(), noise: 0.0002)
        let (e, _) = Synthetic.run(samples, SetConfiguration(order: .eccentricFirst))
        let analyzer = TraceAnalyzer(samples: samples, tier: .fps60, staticNoise: 0)
        let original = e.reps[2].settlement!
        // 粗略拖选第 3 次的区间，误差 0.15 s。
        let recut = analyzer.resettle(roughly: (starts[2] + 0.15)...(original.end + 0.15), order: .eccentricFirst)
        XCTAssertEqual(recut.status, .valid, "\(recut.issues)")
        XCTAssertEqual(recut.settlement!.mcv!, original.mcv!, accuracy: 0.003)
        XCTAssertEqual(recut.settlement!.start, original.start, accuracy: 0.003)
        XCTAssertTrue(recut.isManuallyEdited)
        // 没有动作的区间不给速度。
        XCTAssertEqual(analyzer.resettle(roughly: 0.2...0.8, order: .eccentricFirst).status, .needsReview)
        // 逐帧给定的边界不移动。
        let exact = analyzer.resettle(exactly: ManualBounds(start: original.start + 0.02, end: original.end))
        XCTAssertEqual(exact.settlement!.start, original.start + 0.02)
    }

    func testTrimDecisions() {
        func rep(_ a: Double, _ b: Double, _ st: RepStatus = .valid, _ ex: RepExclusion? = nil) -> RepResult {
            RepResult(source: .automatic, status: st, exclusion: ex, movementStart: a, coarseStart: a + 1, coarseEnd: b)
        }
        let reps = [rep(10, 12), rep(14, 16), rep(18, 20)]
        func d(_ r: [RepResult], confirmed: Bool = true, imported: Bool = false, barbell: Bool = true, shared: Bool = false, on: Bool = true) -> TrimDecision {
            TrimPlanner.decide(isConfirmed: confirmed, isImported: imported, isBarbell: barbell, isShared: shared, isEnabled: on, duration: 60, reps: r)
        }
        XCTAssertEqual(d(reps), .trim(start: 8.5, end: 21.5))
        XCTAssertEqual(d(reps, confirmed: false), .keep(.notConfirmed)); XCTAssertEqual(d(reps, imported: true), .keep(.importedOriginal))
        XCTAssertEqual(d(reps, barbell: false), .keep(.notBarbellVideo)); XCTAssertEqual(d(reps, shared: true), .keep(.sharedAsset))
        XCTAssertEqual(d(reps, on: false), .keep(.disabledByUser)); XCTAssertEqual(d([]), .keep(.noReps))
        XCTAssertEqual(d([rep(10, 12, .needsReview), rep(14, 16)]), .keep(.lowQuality))
        XCTAssertEqual(d(reps + [RepResult(source: .countOnly, status: .countOnly)]), .keep(.unresolvedReps))
        XCTAssertEqual(d(reps + [rep(40, 42, .valid, .outsideSet)]), .trim(start: 8.5, end: 21.5), "组外动作不扩大保留范围")
    }

    func testCSVEscapingAndSchema() {
        var t = CSVTable(name: "x.csv", columns: ["a", "b", "c", "d", "e"])
        t.append([.text("他说\"好\",\n行"), .empty, .number(0), .flag(true), .number(0.1)])
        t.append([.text("=1+1"), .int(5), .number(.nan), .opt(nil as Double?), .date(Date(timeIntervalSince1970: 0))])
        XCTAssertEqual(String(decoding: t.encoded(), as: UTF8.self),
                       "a,b,c,d,e\r\n\"他说\"\"好\"\",\n行\",,0,true,0.1\r\n'=1+1,5,,,1970-01-01T00:00:00.000Z\r\n")
        let tables = CSVSchema.emptyTables()
        XCTAssertEqual(tables.map(\.name), ["workouts.csv", "sets.csv", "reps.csv", "assessments.csv", "assessment_trials.csv", "body_measurements.csv", "lvp_profiles.csv"])
        for t in tables { XCTAssertEqual(Set(t.columns).count, t.columns.count, t.name) }
        XCTAssertFalse(tables.flatMap(\.columns).contains { $0.lowercased().contains("path") }, "不得导出本机路径")
    }
}
