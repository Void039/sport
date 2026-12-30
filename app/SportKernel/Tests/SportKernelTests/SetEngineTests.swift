import XCTest
@testable import SportKernel

final class SetEngineTests: XCTestCase {
    let squat = SetConfiguration(order: .eccentricFirst)
    let pull = SetConfiguration(order: .concentricFirst)

    /// 深蹲：站定、下蹲、起立、顶端停顿。
    func squats(_ peaks: [Double], q: Double = 1, topPause: Double = 0.6, bottomPause: Double = 0) -> Script {
        var s = Script(); s.hold(1)
        for p in peaks { s.half(1.0, distance: -0.45); if bottomPause > 0 { s.hold(bottomPause) }; s.lift(peak: p, q: q); s.hold(topPause) }
        s.hold(0.5)
        return s
    }

    func testCountsAndVelocitiesAcrossFrameRates() {
        let peaks = [1.0, 0.95, 0.9, 0.85, 0.8], m = squats(peaks).motion()
        var reference: [Double] = []
        for (hz, tier) in [(60.0, FrameRateTier.fps60), (60000.0 / 1001, .fps60), (120, .fps120), (120000.0 / 1001, .fps120), (240, .fps240), (240000.0 / 1001, .fps240)] {
            var c = squat; c.tier = tier
            let (e, events) = Synthetic.run(Synthetic.samples(m, hz: hz), c)
            XCTAssertEqual(e.reps.count, 5, "\(hz)")
            XCTAssertTrue(e.reps.allSatisfy { $0.status == .valid }, "\(hz) \(e.reps.map(\.issues))")
            XCTAssertEqual(events.spoken.count, 5)
            let v = e.reps.map { $0.settlement!.mcv! }
            if reference.isEmpty { reference = v }
            for (a, b) in zip(v, reference) { XCTAssertEqual(a, b, accuracy: 0.01, "\(hz)") }
        }
        XCTAssertEqual(reference, reference.sorted(by: >))
    }

    func testNoiseDoesNotLoseReps() {
        for noise in [0.0002, 0.0005] {
            for q in [1.0, 2.0] {
                for seed in 1...6 {
                    let m = squats([0.4, 0.8, 1.2], q: q, topPause: 1.0, bottomPause: 0.3).motion()
                    let (e, _) = Synthetic.run(Synthetic.samples(m, noise: noise, seed: UInt64(seed)), squat)
                    XCTAssertEqual(e.reps.count, 3, "噪声 \(noise) q \(q) seed \(seed)")
                    XCTAssertTrue(e.reps.allSatisfy { $0.status == .valid }, "\(e.reps.map(\.issues))")
                }
            }
        }
    }

    func testReplayIsIdenticalToLive() {
        let samples = Synthetic.samples(squats([1.1, 1.0, 0.7]).motion(), hz: 60000.0 / 1001, noise: 0.0004)
        // 实时：样本之间插入看门计时；离线：一次性重放。
        var live = SetEngine(setup: squat), spoken: [Announcement] = []
        for s in samples {
            _ = live.tick(s.time.seconds - 0.004)
            spoken += live.ingest(s).spoken
        }
        _ = live.finish()
        let (offline, events) = Synthetic.run(samples, squat)
        XCTAssertEqual(live.reps.map(\.settlement), offline.reps.map(\.settlement))
        XCTAssertEqual(spoken, events.spoken)
        XCTAssertEqual(live.reps.count, 3)
    }

    /// 结算只依赖粗终点后 5 帧以内的样本，等待不超过 100 ms 加一个源帧。
    func testSettlementLatency() {
        let samples = Synthetic.samples(squats([1.0]).motion())
        var e = SetEngine(setup: squat), at: Double?
        for s in samples where at == nil { if !e.ingest(s).settled.isEmpty { at = s.time.seconds } }
        let wait = at! - e.reps[0].coarseEnd!
        XCTAssertGreaterThanOrEqual(wait, 5.0 / 60 - 0.002)
        XCTAssertLessThanOrEqual(wait, 0.1 + 1.0 / 60 + 1e-6)
    }

    // MARK: E06

    func testStallInEccentricFirstCountsOnce() {
        for pause in [0.1, 0.2, 0.4] {
            var s = Script(); s.hold(1); s.half(1, distance: -0.5); s.half(0.8, distance: 0.3); s.hold(pause); s.half(0.8, distance: 0.2); s.hold(1)
            let (e, events) = Synthetic.run(Synthetic.samples(s.motion()), squat)
            XCTAssertEqual(e.reps.count, 1); XCTAssertEqual(events.spoken.count, 1); XCTAssertEqual(events.retracted, 0)
            XCTAssertEqual(e.reps[0].settlement!.rom, 0.5, accuracy: 0.02)
        }
    }

    func testFirstPullStallWithAndWithoutHistory() {
        for pause in [0.1, 0.2, 0.4] {
            var s = Script(); s.hold(1); s.half(0.8, distance: 0.3); s.hold(pause); s.half(0.8, distance: 0.2); s.hold(0.8); s.half(1, distance: -0.5); s.hold(1)
            let samples = Synthetic.samples(s.motion())
            var known = pull; known.historyROM = 0.5
            let (a, ea) = Synthetic.run(samples, known)
            XCTAssertEqual(a.reps.count, 1); XCTAssertEqual(ea.spoken.count, 1); XCTAssertEqual(ea.retracted, 0)
            let (b, eb) = Synthetic.run(samples, pull)
            XCTAssertEqual(b.reps.count, 1, "停顿 \(pause)")
            XCTAssertEqual(b.reps[0].settlement?.rom ?? 0, 0.5, accuracy: 0.02)
            XCTAssertTrue(b.reps[0].issues.contains(.mergedAfterResume))
            // 停顿短于尾部等待时直接合并，不会先播报。
            XCTAssertEqual(eb.spoken.count, eb.retracted + 1)
            if pause >= 0.2 { XCTAssertEqual(eb.retracted, 1) }
        }
    }

    func testConsecutivePullsAndFailedRep() {
        var s = Script(); s.hold(1)
        for _ in 0..<3 { s.lift(peak: 0.9, rom: 0.5); s.hold(0.5); s.half(0.9, distance: -0.5); s.hold(0.4) }
        let (e, events) = Synthetic.run(Synthetic.samples(s.motion()), pull)
        XCTAssertEqual(e.reps.count, 3); XCTAssertEqual(events.spoken.count, 3)

        var f = Script(); f.hold(1); f.half(1, distance: -0.5); f.half(0.8, distance: 0.3); f.hold(0.3); f.half(1, distance: -0.3); f.hold(1)
        let (g, eg) = Synthetic.run(Synthetic.samples(f.motion()), squat)
        XCTAssertEqual(eg.incomplete, 1); XCTAssertEqual(eg.spoken.count, 0)
        XCTAssertEqual(g.reps.map(\.status), [.incomplete])
        XCTAssertFalse(g.reps[0].isCounted)
    }

    func testPreTensionIsNotPartOfTheRep() {
        // 先预紧 2 cm、停 1 s，再正式拉起。预紧和停顿不得计入时长。
        var s = Script(); s.hold(1); s.half(0.25, distance: 0.02); s.hold(1); let T = s.lift(peak: 0.9, rom: 0.5); s.hold(1)
        let (e, _) = Synthetic.run(Synthetic.samples(s.motion()), pull)
        XCTAssertEqual(e.reps.count, 1)
        XCTAssertLessThan(e.reps[0].settlement!.duration, T + 0.02)
    }

    func testWalkOutIsNotCounted() {
        // 出杠：微抬、后退 0.5 m、站定，再做 2 次。
        var s = Script(); s.hold(1); s.half(0.4, distance: 0.04); s.hold(2); s.hold(0.6)
        for _ in 0..<2 { s.half(1, distance: -0.45); s.lift(peak: 0.9); s.hold(0.5) }
        let x: (Double) -> Double = { t in t < 1.5 ? 0 : t < 3.3 ? 0.5 * (t - 1.5) / 1.8 : 0.5 }
        let (e, events) = Synthetic.run(Synthetic.samples(s.motion(), x: x), squat)
        XCTAssertEqual(e.reps.count, 2)
        XCTAssertTrue(events.contains(.walked))
        // 0.01 m/s 的横向微动不算走步。
        var c = Script(); c.hold(1.5); c.half(1, distance: -0.45); c.lift(peak: 0.9); c.hold(1)
        let (h, eh) = Synthetic.run(Synthetic.samples(c.motion(), x: { 0.01 * $0 }), squat)
        XCTAssertEqual(h.reps.count, 1)
        XCTAssertFalse(eh.contains(.walked))
    }

    /// 走步看速度也看累计位移：慢速横移 6 厘米不算，慢慢挪出 30 厘米要算。
    func testSlowSidewaysDriftUsesDisplacement() {
        func walked(speed: Double, seconds: Double) -> Bool {
            var s = Script(); s.hold(1.5 + seconds + 1)
            let x: (Double) -> Double = { speed * min(max($0 - 1.5, 0), seconds) }
            return Synthetic.run(Synthetic.samples(s.motion(), x: x), squat).1.contains(.walked)
        }
        XCTAssertFalse(walked(speed: 0.06, seconds: 1))
        XCTAssertTrue(walked(speed: 0.06, seconds: 5))
        XCTAssertTrue(walked(speed: 0.15, seconds: 1))
    }

    // MARK: 失锁与缺口

    /// 结算层自己也要拦住长缺口，不能只靠上游先把样本切段。
    func testSettlerRejectsLongGapInsideOneSegment() {
        var s = Script(); s.hold(1); s.half(1, distance: -0.45); let T = s.lift(peak: 0.9); s.hold(1)
        let m = s.motion(), times = (0..<Int(m.end * 60)).map { Double($0) / 60 }
        let settler = RepSettler(settler: SettlementEngine(), resampler: GridResampler(tier: .fps60, gridHz: 60), staticNoise: 0)
        func result(_ gaps: [Gap]) -> RepResult {
            var r = RepResult(source: .automatic, status: .needsReview, movementStart: 1, coarseStart: 2.1, coarseEnd: 2 + T)
            settler.settle(&r, in: SegmentView(times: times[...], ys: times.map { m($0) }[...], gaps: gaps, recalibrated: false),
                           lastIndex: GridResampler.lastIndex(coarseEnd: 2 + T, tail: 5, hz: 60), manual: nil)
            return r
        }
        XCTAssertEqual(result([]).status, .valid)
        let long = result([Gap(start: 2.3, end: 2.42, tooLong: true)])
        XCTAssertEqual(long.issues, [.trackingGap])
        XCTAssertNil(long.settlement)
    }

    func testLockMonitorReferenceCases() {
        func alerts(_ events: [(Double, Bool?)]) -> [Double] {
            var m = LockMonitor(start: 0), out: [Double] = []
            for (ms, q) in events {
                if m.tick(ms / 1000) { out.append(ms) }
                if let q { _ = m.observe(ms / 1000, qualified: q) }
            }
            return out
        }
        XCTAssertEqual(alerts([(200, false), (500, false), (501, nil), (800, false)]), [501])
        XCTAssertEqual(alerts([(500, nil), (501, nil), (900, nil)]), [501])
        XCTAssertEqual(alerts([(20, false), (480, true), (501, nil), (510, true), (530, false), (1011, nil)]), [501, 1011])
    }

    func testShortAndLongGaps() {
        var s = Script(); s.hold(1); s.half(1, distance: -0.45); let T = s.lift(peak: 0.9); s.hold(1)
        let m = s.motion(), start = 2.0
        // 单帧丢失：确认重捕要两帧，缺口 3 帧。59.94 fps 下同样应视为 50 ms 以内。
        for hz in [60.0, 60000.0 / 1001] {
            let mid = Int((start + T * 0.35) * hz)
            let (e, _) = Synthetic.run(Synthetic.samples(m, hz: hz, drop: { $0 == mid }), squat)
            XCTAssertEqual(e.reps.first?.status, .valid, "\(hz) \(e.reps.map(\.issues))")
        }
        // 缺口盖住终点。
        let endFrame = Int((start + T) * 60)
        let (k, ek) = Synthetic.run(Synthetic.samples(m, drop: { $0 == endFrame }), squat)
        XCTAssertEqual(k.reps.first?.status, .needsReview)
        XCTAssertEqual(ek.spoken.count, 0)
        // 100 ms 缺口：计次保留，速度留空。
        let mid = Int((start + T * 0.35) * 60)
        let (l, el) = Synthetic.run(Synthetic.samples(m, drop: { (mid..<(mid + 6)).contains($0) }), squat)
        XCTAssertEqual(l.reps.count, 1)
        XCTAssertEqual(l.reps[0].issues, [.trackingGap])
        XCTAssertTrue(l.reps[0].isCounted)
        XCTAssertNil(l.reps[0].velocity(.mcv))
        XCTAssertEqual(el.spoken.count, 0)
    }

    func testLongOcclusionAlertsOnceAndRecovers() {
        var s = Script(); s.hold(1); s.half(1, distance: -0.45); s.lift(peak: 0.9); s.hold(2.5); s.half(1, distance: -0.45); s.lift(peak: 0.8); s.hold(1)
        let (e, events) = Synthetic.run(Synthetic.samples(s.motion(), drop: { (200..<280).contains($0) }), squat)
        XCTAssertEqual(events.filter { if case .lockLost = $0 { true } else { false } }.count, 1)
        XCTAssertEqual(e.reps.count, 2)
        XCTAssertTrue(e.reps.allSatisfy { $0.status == .valid }, "\(e.reps.map(\.issues))")
    }

    func testTruncatedTailIsFlagged() {
        let all = Synthetic.samples(squats([0.9], topPause: 1).motion())
        var e = SetEngine(setup: squat)
        var full = SetEngine(setup: squat)
        for s in all { _ = full.ingest(s) }
        let end = full.reps[0].coarseEnd!
        // 粗终点之后刚够确认、尾部未满。
        for s in all where s.time.seconds <= end + 0.082 { _ = e.ingest(s) }
        let events = e.finish()
        if let r = events.settled.first {
            XCTAssertEqual(r.status, .needsReview)
            XCTAssertEqual(r.issues, [.missingTail])
        } else { XCTAssertTrue(e.reps.isEmpty) }
        XCTAssertTrue(events.spoken.isEmpty)
    }

    // MARK: 播报与 VL

    func testAnnouncementFallsBackToMean() {
        let a = Announcement(preferred: .mpv, mcv: 0.614, mpv: nil)!
        XCTAssertEqual(a.metric, .mcv)
        XCTAssertEqual(a.tokens, [.meanPrefix, .digit(0), .point, .digit(6), .digit(1)])
        let b = Announcement(preferred: .mpv, mcv: 0.647, mpv: 1.005)!
        XCTAssertEqual(b.spokenText, SpeedFormat.text(1.005))
        XCTAssertFalse(b.isSubstitute)
        XCTAssertNil(Announcement(preferred: .mpv, mcv: nil, mpv: nil))
        XCTAssertEqual(SpeedFormat.text(0.6), "0.60")
        XCTAssertEqual(SpeedFormat.text(1.07), "1.07")
    }

    func testVelocityLossExample() {
        var t = VelocityLossTracker(thresholdPercent: 20)
        let r = [0.50, 0.45, nil, 0.60, 0.48].map { t.add($0) }
        XCTAssertEqual(r.map { $0.loss.map { ($0 * 1e6).rounded() / 1e6 } }, [0, 10, nil, 0, 20])
        XCTAssertEqual(r.map(\.reached), [false, false, false, false, true])
        XCTAssertFalse(t.add(0.3).reached)
    }

    func testVelocityLossTriggersOnceInSet() {
        var c = squat; c.velocityLossThreshold = 20
        let (e, events) = Synthetic.run(Synthetic.samples(squats([1.0, 0.95, 0.75, 0.7]).motion()), c)
        XCTAssertEqual(e.reps.count, 4)
        XCTAssertEqual(events.filter { if case .velocityLossReached = $0 { true } else { false } }.count, 1)
        XCTAssertTrue(e.velocityLoss.hasTriggered)
    }

    // MARK: 疑似换组

    func testEndSetPromptAndAutoStop() {
        var s = squats([0.9]); s.hold(95)
        let (e, events) = Synthetic.run(Synthetic.samples(s.motion()), squat)
        let end = e.reps[0].coarseEnd!
        let asked = events.compactMap { if case .askEndSet(let t) = $0 { t } else { nil } }
        let stopped = events.compactMap { if case .autoStop(let t) = $0 { t } else { nil } }
        XCTAssertEqual(asked.count, 1); XCTAssertEqual(stopped.count, 1)
        XCTAssertEqual(asked[0] - end, 60, accuracy: 0.05)
        XCTAssertEqual(stopped[0] - asked[0], 30, accuracy: 0.05)
        // 组内停顿 30 s 不提示。
        var short = squats([0.9]); short.hold(30); short.half(1, distance: -0.45); short.lift(peak: 0.8); short.hold(1)
        let (f, ef) = Synthetic.run(Synthetic.samples(short.motion()), squat)
        XCTAssertEqual(f.reps.count, 2)
        XCTAssertFalse(ef.contains { if case .askEndSet = $0 { true } else { false } })
        XCTAssertTrue(f.suspectedBoundaries.isEmpty)
    }

    func testContinueRecordsSuspectedBoundary() {
        var s = squats([0.9]); s.hold(170); s.half(1, distance: -0.45); s.lift(peak: 0.8); s.hold(1)
        var e = SetEngine(setup: squat), stops = 0
        for x in Synthetic.samples(s.motion()) {
            for ev in e.ingest(x) {
                if case .askEndSet = ev { e.continueSet() }
                if case .autoStop = ev { stops += 1 }
            }
        }
        XCTAssertEqual(stops, 0)
        XCTAssertEqual(e.reps.count, 2)
        XCTAssertEqual(e.suspectedBoundaries.count, 1)
    }

    func testOlympicRecordsWithoutCounting() {
        var c = squat; c.order = .olympic
        let (e, events) = Synthetic.run(Synthetic.samples(squats([1.6, 1.6]).motion()), c)
        XCTAssertTrue(e.reps.isEmpty); XCTAssertTrue(events.settled.isEmpty)
    }

    func testRecalibrationStartsNewSegment() {
        var samples = Synthetic.samples(squats([0.9, 0.9]).motion())
        // 第一次下蹲途中重新标定：该次作废，不得跨段结算。
        for i in samples.indices where samples[i].time.seconds > 1.4 { samples[i].calibration = 1 }
        let (e, _) = Synthetic.run(samples, squat)
        XCTAssertLessThanOrEqual(e.reps.filter { $0.status == .valid }.count, 1)
        XCTAssertTrue(e.reps.filter { $0.status == .valid }.allSatisfy { $0.settlement!.start > 2.4 })
    }
}
