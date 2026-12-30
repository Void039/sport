import XCTest
@testable import SportKernel

/// 合成的杠铃片画面：深色片、浅色背景、内圈与轴头，带抗锯齿和噪声。
struct PlateScene {
    var width = 480, height = 640
    var pixels: [UInt8]
    init(cx: Double, cy: Double, radius: Double, aspect: Double = 1, plate: Double = 45, background: Double = 150, noise: Double = 0, blur: Double = 0.8,
         occlusion: ClosedRange<Double>? = nil, clutter: Bool = true, rng: inout TestRandom) {
        pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let dx = Double(x) - cx, dy = (Double(y) - cy) / aspect, r = (dx * dx + dy * dy).squareRoot()
                func edge(_ R: Double) -> Double { min(max((R - r) / (2 * blur) + 0.5, 0), 1) }
                var v = background + (clutter ? 12 * sin(Double(x) / 37) + (y % 160 < 6 ? -70 : 0) : 0)
                v += (plate - v) * edge(radius)
                v += (90 - v) * edge(radius * 0.8) * 0.4
                v += (200 - v) * edge(radius * 0.12)
                if let o = occlusion, o.contains(Double(x)) { v = 110 }
                if noise > 0 { v += noise * rng.gauss() }
                pixels[y * width + x] = UInt8(min(max(v.rounded(), 0), 255))
            }
        }
    }
    func use<T>(_ f: (GrayImage) -> T) -> T { pixels.withUnsafeBufferPointer { f(GrayImage(base: $0.baseAddress!, width: width, height: height, rowBytes: width)) } }
}

final class PlateTests: XCTestCase {
    func testCalibrationFromRoughCircle() {
        var rng = TestRandom(1)
        let s = PlateScene(cx: 241.3, cy: 318.7, radius: 96, aspect: 0.985, noise: 4, rng: &rng)
        for (dx, dy, k) in [(0.0, 0.0, 1.0), (7, -6, 1.06), (-8, 5, 0.94)] {
            let f = s.use { PlateLocator().calibrate($0, drawn: PlateOutline(cx: 241 + dx, cy: 319 + dy, radius: 96 * k)) }!
            XCTAssertEqual(f.outline.cx, 241.3, accuracy: 0.1); XCTAssertEqual(f.outline.cy, 318.7, accuracy: 0.1)
            XCTAssertEqual(f.outline.verticalDiameter, 2 * 96 * 0.985, accuracy: 0.4)
            XCTAssertEqual(f.quadrants, 4); XCTAssertGreaterThan(f.inlierFraction, 0.9)
            XCTAssertLessThan(f.rms / f.outline.verticalDiameter, 0.01)
        }
    }

    func testCalibratorScaleAndRejections() {
        var rng = TestRandom(2), c = PlateCalibrator(), shaky = PlateCalibrator()
        for i in 0..<20 {
            let t = Double(i) / 60
            let a = PlateScene(cx: 240, cy: 320, radius: 96, noise: 4, rng: &rng).use { PlateLocator().calibrate($0, drawn: PlateOutline(cx: 242, cy: 317, radius: 98)) }!
            c.add(t: t, fit: a)
            shaky.add(t: t, fit: PlateScene(cx: 240, cy: 320 + 0.5 * Double(i), radius: 96, noise: 4, rng: &rng).use { PlateLocator().calibrate($0, drawn: PlateOutline(cx: 240, cy: 320 + 0.5 * Double(i), radius: 96)) }!)
        }
        guard case .success(let s) = c.finish(plateDiameter: 0.45, up: Vector2(0, -1)) else { return XCTFail() }
        XCTAssertEqual(s.metersPerPixel, 0.45 / 192, accuracy: 0.45 / 192 * 0.004)
        XCTAssertLessThan(s.staticNoise, 0.0002)
        let up = s.meters(Vector2(s.origin.x + 10, s.origin.y - 100))
        XCTAssertEqual(up.y, 100 * s.metersPerPixel, accuracy: 1e-9); XCTAssertEqual(up.x, 10 * s.metersPerPixel, accuracy: 1e-9)
        guard case .failure(let f) = shaky.finish(plateDiameter: 0.45, up: Vector2(0, -1)) else { return XCTFail() }
        XCTAssertEqual(f.issues, [.plateUnstable])
    }

    /// 从画面到速度的整条链路：渲染一次深蹲，追踪、结算，与真值比较。
    func testTrackingToVelocityEndToEnd() {
        var rng = TestRandom(3), s = Script()
        s.hold(0.5); s.half(0.9, distance: -0.45); let T = s.lift(peak: 0.9); s.hold(0.4)
        let m = s.motion(), scale = 0.45 / 120.0      // 半径 60 像素，行程 120 像素
        var cal = PlateCalibrator()
        for i in 0..<16 {
            cal.add(t: Double(i) / 60, fit: PlateScene(cx: 240, cy: 250, radius: 60, noise: 4, rng: &rng).use { PlateLocator().calibrate($0, drawn: PlateOutline(cx: 243, cy: 248, radius: 62)) }!)
        }
        guard case .success(let snap) = cal.finish(plateDiameter: 0.45, up: Vector2(0, -1)), var tracker = PlateTracker(snapshot: snap) else { return XCTFail() }
        var engine = SetEngine(setup: SetConfiguration(order: .eccentricFirst, staticNoise: snap.staticNoise)), events: [SetEvent] = [], error: [Double] = [], i = 0
        while Double(i) / 60 <= s.duration + 0.3 {
            let t = Double(i) / 60, scene = PlateScene(cx: 240 + 3 * sin(t), cy: 250 - m(t) / scale, radius: 60, noise: 4, rng: &rng)
            let o = scene.use { tracker.process($0, time: SampleTime(tick: Int64(i), timescale: 60)) }
            XCTAssertEqual(o.state, .measured, "第 \(i) 帧")
            if let y = o.y { error.append(y - m(t)) }
            events += engine.ingest(o)
            i += 1
        }
        events += engine.finish()
        XCTAssertEqual(engine.reps.count, 1)
        let r = engine.reps[0].settlement!
        XCTAssertEqual(r.rom, 0.45, accuracy: 0.01)
        XCTAssertEqual(r.pcv, 0.9, accuracy: 0.02)
        XCTAssertEqual(r.duration, T, accuracy: 0.08)
        print("合成画面位置误差 SD \(Stats.populationSD(error) * 1000) mm，结算噪声估计 \(r.positionNoise * 1000) mm")
        XCTAssertLessThan(Stats.populationSD(error), 0.001)
    }

    func testOcclusionLosesLockInsteadOfDrifting() {
        var rng = TestRandom(4), cal = PlateCalibrator()
        for i in 0..<16 { cal.add(t: Double(i) / 60, fit: PlateScene(cx: 240, cy: 320, radius: 90, noise: 4, rng: &rng).use { PlateLocator().calibrate($0, drawn: PlateOutline(cx: 240, cy: 320, radius: 90)) }!) }
        guard case .success(let snap) = cal.finish(plateDiameter: 0.45, up: Vector2(0, -1)), var tracker = PlateTracker(snapshot: snap) else { return XCTFail() }
        func frame(_ i: Int, _ o: ClosedRange<Double>?) -> TrackSample {
            PlateScene(cx: 240, cy: 320, radius: 90, noise: 4, occlusion: o, rng: &rng).use { tracker.process($0, time: SampleTime(tick: Int64(i), timescale: 60)) }
        }
        XCTAssertEqual(frame(0, nil).state, .measured)
        // 挡住四分之一仍可追踪，位置不受影响。
        let part = frame(1, 140...180)
        XCTAssertEqual(part.state, .measured); XCTAssertEqual(part.y!, 0, accuracy: 0.001)
        // 挡住大半必须报缺失，不能给米制位置。
        let most = frame(2, 100...300)
        XCTAssertFalse(most.state.isTrusted); XCTAssertNil(most.y)
        XCTAssertEqual(frame(3, nil).state, .measured)
    }

    func testAttitudeAndPrecheck() {
        let up = CameraAttitude(gravityX: 0, y: -1, z: 0, orientation: .portrait)!
        XCTAssertEqual(up.up.x, 0, accuracy: 1e-12); XCTAssertEqual(up.up.y, -1, accuracy: 1e-12); XCTAssertEqual(up.rollDegrees, 0, accuracy: 1e-9)
        for (g, o) in [((-1.0, 0.0), ViewOrientation.landscapeRight), ((1, 0), .landscapeLeft), ((0, 1), .portraitUpsideDown)] {
            let a = CameraAttitude(gravityX: g.0, y: g.1, z: 0, orientation: o)!
            XCTAssertEqual(a.up.y, -1, accuracy: 1e-12, "\(o)"); XCTAssertEqual(a.rollDegrees, 0, accuracy: 1e-9)
        }
        let tilt = CameraAttitude(gravityX: sin(6 * .pi / 180), y: -cos(6 * .pi / 180), z: 0, orientation: .portrait)!
        XCTAssertEqual(abs(tilt.rollDegrees), 6, accuracy: 1e-6)
        let pitch = CameraAttitude(gravityX: 0, y: -cos(0.2), z: -sin(0.2), orientation: .portrait)!
        XCTAssertEqual(abs(pitch.pitchDegrees), 0.2 * 180 / .pi, accuracy: 1e-6)
        XCTAssertNil(CameraAttitude(gravityX: 0, y: 0, z: -1, orientation: .portrait))
        func check(_ a: CameraAttitude?, _ c: Vector2, exposure: Double = 0.004, fps: Double = 60) -> [PrecheckIssue] {
            Precheck.evaluate(PrecheckInput(attitude: a, center: c, width: 1080, height: 1920, exposureSeconds: exposure, maximumExposure: 0.004, isUnderexposed: false,
                                            measuredFrameRate: fps, requiredFrameRate: 60, freeBytes: 10, requiredBytes: 5, isThermallyLimited: false))
        }
        XCTAssertEqual(check(up, Vector2(540, 960)), [])
        XCTAssertEqual(check(tilt, Vector2(540, 960)), [.roll]); XCTAssertEqual(check(pitch, Vector2(540, 960)), [.pitch])
        XCTAssertEqual(check(up, Vector2(100, 960)), [.outsideSafeArea]); XCTAssertEqual(check(nil, Vector2(540, 960), exposure: 0.008, fps: 50), [.noAttitude, .exposureTooLong, .frameRateTooLow])
    }

    func testTagGeometry() {
        XCTAssertEqual(TagCalibration.detectionEdge(printedPattern: 0.080), 0.060, accuracy: 1e-12)
        XCTAssertEqual(TagCalibration.maximumEdge(inDisc: 0.100), 0.05303, accuracy: 1e-5)
        let square = [Vector2(200, 300), Vector2(240, 300), Vector2(240, 340), Vector2(200, 340)]
        let frames = [[Vector2]](repeating: square, count: 15)
        let good = TagCalibration.make(frames: frames, edge: 0.06, up: Vector2(0, -1), knownDistances: [(Vector2(220, 100), Vector2(220, 300), 0.30)])
        guard case .success(let s) = good else { return XCTFail() }
        XCTAssertFalse(s.isEngineeringOnly)
        let p = s.meters(Vector2(220, 120)); XCTAssertEqual(p.y, 0.30, accuracy: 1e-9); XCTAssertEqual(p.x, 0, accuracy: 1e-9)
        XCTAssertEqual(s.meters(Vector2(260, 320)).x, 0.06, accuracy: 1e-9)
        guard case .success(let off) = TagCalibration.make(frames: frames, edge: 0.06, up: Vector2(0, -1), knownDistances: [(Vector2(220, 100), Vector2(220, 300), 0.31)]) else { return XCTFail() }
        XCTAssertTrue(off.isEngineeringOnly)
        guard case .success(let none) = TagCalibration.make(frames: frames, edge: 0.06, up: Vector2(0, -1), knownDistances: []) else { return XCTFail() }
        XCTAssertTrue(none.isEngineeringOnly, "没有独立标尺时只作对照")
        let small = square.map { Vector2($0.x / 2, $0.y / 2) }
        XCTAssertEqual(TagCalibration.make(frames: [[Vector2]](repeating: small, count: 15), edge: 0.06, up: Vector2(0, -1), knownDistances: []).failureIssues, [.tagTooSmall])
    }
}

extension Result where Failure == CalibrationFailure {
    var failureIssues: [PrecheckIssue]? { if case .failure(let f) = self { f.issues } else { nil } }
}
