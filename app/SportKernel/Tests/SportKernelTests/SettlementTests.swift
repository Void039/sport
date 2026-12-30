import XCTest
@testable import SportKernel

final class SettlementTests: XCTestCase {
    let engine = SettlementEngine()

    func testFilterConstants() {
        XCTAssertEqual(SignalChain.accelerationNoiseGain, 621.6, accuracy: 0.5)
        XCTAssertEqual(SignalChain.residualNoiseRatio, 0.801, accuracy: 0.002)
        XCTAssertEqual(engine.band(positionNoise: 0.0002)!, 0.5, accuracy: 0.005)
        XCTAssertEqual(engine.band(positionNoise: 0.0005)!, 1.243, accuracy: 0.005)
        XCTAssertNil(engine.band(positionNoise: 0.0011))
        XCTAssertNil(SignalChain.zeroPhaseLowpass([Double](repeating: 0, count: 12)))
        // 常数不变；直线只剩 12 点填充的瞬态，不超过 0.02 mm。
        for a in SignalChain.zeroPhaseLowpass([Double](repeating: 1.5, count: 40))! { XCTAssertEqual(a, 1.5, accuracy: 1e-12) }
        let line = (0..<40).map { 1.5 + 0.02 * Double($0) }
        for (a, b) in zip(SignalChain.zeroPhaseLowpass(line)!, line) { XCTAssertEqual(a, b, accuracy: 2e-5) }
    }

    func testDualPassCutoffIsSevenHertz() {
        let n = 1200, y = (0..<n).map { sin(2 * .pi * 7 * Double($0) / 60) }
        let f = SignalChain.zeroPhaseLowpass(y)!
        let mid = 300..<900
        let ratio = (mid.reduce(0) { $0 + f[$1] * f[$1] } / mid.reduce(0) { $0 + y[$1] * y[$1] }).squareRoot()
        XCTAssertEqual(ratio, 1 / 2.0.squareRoot(), accuracy: 1e-3)
    }

    func testFirstPeakUsesProminence() {
        XCTAssertEqual(engine.firstPeak([0, 0.05, 0.04, 0.2, 0.6, 1, 0.5, 0], 0, 7), 5)
        XCTAssertEqual(engine.firstPeak([0, 0.5, 0.8, 0.6, 0.7, 0.9, 0.4, 0], 0, 7), 2)
    }

    /// 与 docs/06-设计规则复算.mjs 的 E08 序列逐位一致。
    func testCrossBranchSeriesMatchesReferenceScript() throws {
        let expectedMPV: [Double?] = [0.703, 0.690, 0.677, nil, nil, 0.591, 0.579, 0.567]
        let expectedMCV = [0.647, 0.636, 0.624, 0.614, 0.601, 0.591, 0.579, 0.567]
        var rng = TestRandom(1), mpv: [Double?] = [], mcv: [Double?] = []
        for i in 0..<8 {
            let k = 1 - 0.02 * Double(i), w = Synthetic.touchAndGo(peak: 1.10 * k, duration: 0.45 / k)
            let (win, shift) = Synthetic.window(w.motion, start: -1.4, phase: 0.3, coarse: w.coarse, rng: &rng)
            let s = try engine.settle(win, startHint: w.hint + shift, endHint: w.coarse + shift)
            XCTAssertEqual(s.mcv!, expectedMCV[i], accuracy: 0.00051)
            if let e = expectedMPV[i] { XCTAssertEqual(s.mpv!, e, accuracy: 0.00051) } else {
                XCTAssertNil(s.mpv)
                XCTAssertEqual(s.branch, .uncertain)
                XCTAssertNil(s.propulsionEnd)
            }
            mpv.append(s.mpv); mcv.append(s.mcv)
        }
        func hit(_ v: [Double?]) -> Int? {
            var t = VelocityLossTracker(thresholdPercent: 15)
            return v.firstIndex { t.add($0).reached }.map { $0 + 1 }
        }
        XCTAssertEqual(hit(mpv), 6)
        XCTAssertNil(hit(mcv))
    }

    func testNoiseBandLimitsBranchMixing() throws {
        var rng = TestRandom(5)
        for noise in [0.0002, 0.0005, 0.001] {
            var worst = 0.0
            for v in stride(from: 0.90, through: 1.40, by: 0.04) {
                let w = Synthetic.touchAndGo(peak: v, duration: 0.45)
                var fallback = 0, propulsive = 0
                for _ in 0..<120 {
                    let (win, shift) = Synthetic.window(w.motion, start: -1.4, phase: rng.uniform(), coarse: w.coarse, noise: noise, rng: &rng)
                    let s = try engine.settle(win, startHint: w.hint + shift, endHint: w.coarse + shift)
                    if s.branch == .fallback { fallback += 1 }
                    if s.branch == .propulsive { propulsive += 1 }
                }
                worst = max(worst, Double(min(fallback, propulsive)) / 1.2)
            }
            XCTAssertLessThanOrEqual(worst, 5, "噪声 \(noise)")
        }
    }

    func testManualBoundsAreNotMoved() throws {
        var s = Script(); s.hold(1); let T = s.lift(peak: 0.9); s.hold(1)
        let m = s.motion()
        let win = GridWindow(firstIndex: 0, y: (0..<150).map { m(Double($0) / 60) })
        let r = try engine.settle(win, startHint: 0, endHint: 0, manual: ManualBounds(start: 1.02, end: 1 + T - 0.02))
        XCTAssertEqual(r.start, 1.02); XCTAssertEqual(r.end, 1 + T - 0.02)
        let oly = try engine.settle(win, startHint: 0, endHint: 0, manual: ManualBounds(start: 1.02, end: 1 + T, isOlympic: true))
        XCTAssertNil(oly.mcv); XCTAssertNil(oly.mpv)
        XCTAssertEqual(oly.pcv, 0.9, accuracy: 0.01)
        XCTAssertEqual(oly.rom, 0.45, accuracy: 0.01)
        let withPropulsion = try engine.settle(win, startHint: 0, endHint: 0, manual: ManualBounds(start: 1.02, end: 1 + T, propulsionEnd: 1.4, isOlympic: true))
        XCTAssertNotNil(withPropulsion.mpv)
        XCTAssertThrowsError(try engine.settle(win, startHint: 0, endHint: 0, manual: ManualBounds(start: 1.5, end: 1.4)))
    }

    /// 120 fps 降到 60 时，50 Hz 抖动会混叠成 10 Hz。抗混叠要压到 2% 以内，且不影响动作频段。
    func testDecimationRejectsAliases() {
        func gain(_ hz: Double) -> Double {
            let x = (0..<240).map { sin(2 * .pi * hz * Double($0) / 120 + 0.7) }, y = SignalChain.halve(x)
            func rms(_ v: ArraySlice<Double>) -> Double { (v.reduce(0) { $0 + $1 * $1 } / Double(v.count)).squareRoot() }
            return rms(y[10..<110]) / rms(stride(from: 0, to: 240, by: 2).map { x[$0] }[10..<110])
        }
        XCTAssertLessThan(gain(50), 0.02)
        XCTAssertEqual(gain(3), 1, accuracy: 0.002)
    }
}
