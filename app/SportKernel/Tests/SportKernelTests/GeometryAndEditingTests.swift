import XCTest
@testable import SportKernel

final class GeometryAndEditingTests: XCTestCase {
    func testAspectFitRoundTrip() {
        let m = AspectFitMapping(content: Vector2(1080, 1920), container: Vector2(390, 700))!
        let c = m.toView(Vector2(540, 960)); XCTAssertEqual(c.x, 195, accuracy: 1e-9); XCTAssertEqual(c.y, 350, accuracy: 1e-9)
        for p in [Vector2(0, 0), Vector2(1080, 1920), Vector2(333, 777)] {
            let q = m.toContent(m.toView(p)); XCTAssertEqual(q.x, p.x, accuracy: 1e-9); XCTAssertEqual(q.y, p.y, accuracy: 1e-9)
        }
        XCTAssertNil(AspectFitMapping(content: Vector2(0, 1), container: Vector2(1, 1)))
    }

    func testQuarterTurns() {
        let s = Vector2(1920, 1080)
        XCTAssertEqual(QuarterTurn(a: 0, b: 1, c: -1, d: 0), .right)
        XCTAssertEqual(QuarterTurn(a: -1, b: 0, c: 0, d: -1), .half)
        XCTAssertNil(QuarterTurn(a: -1, b: 0, c: 0, d: 1), "镜像不处理")
        for q in QuarterTurn.allCases {
            let d = q.displaySize(encoded: s)
            for p in [Vector2(0, 0), Vector2(100, 200), s] {
                let r = q.toDisplay(p, encoded: s)
                XCTAssertTrue(r.x >= 0 && r.y >= 0 && r.x <= d.x && r.y <= d.y)
                XCTAssertEqual(q.toEncoded(r, encoded: s), p)
            }
            // 方向与位置的换算一致。
            let up = q.directionToEncoded(Vector2(0, -1)), a = q.toEncoded(Vector2(500, 500), encoded: s), b = q.toEncoded(Vector2(500, 499), encoded: s)
            XCTAssertEqual(b.x - a.x, up.x, accuracy: 1e-9); XCTAssertEqual(b.y - a.y, up.y, accuracy: 1e-9)
        }
        // 与 AVFoundation 竖拍矩阵 (0,1,-1,0,tx=1080,ty=0) 一致：编码 (0,0) 落在显示右上角。
        XCTAssertEqual(QuarterTurn.right.toDisplay(Vector2(0, 0), encoded: s), Vector2(1080, 0))
    }

    func testBackgroundMonitor() {
        var rng = TestRandom(6)
        let w = 540, h = 960
        var base = [Double](repeating: 0, count: (w + 40) * (h + 40))
        for i in base.indices { base[i] = 90 + 60 * sin(Double(i % (w + 40)) / 5) * cos(Double(i / (w + 40)) / 7) }
        func frame(_ dx: Int, _ dy: Int) -> [UInt8] {
            (0..<(w * h)).map { i in UInt8(min(max(base[(i / w + 20 + dy) * (w + 40) + i % w + 20 + dx] + 3 * rng.gauss(), 0), 255)) }
        }
        func with<T>(_ p: [UInt8], _ f: (GrayImage) -> T) -> T { p.withUnsafeBufferPointer { f(GrayImage(base: $0.baseAddress!, width: w, height: h, rowBytes: w)) } }
        let m = with(frame(0, 0)) { BackgroundMonitor($0, avoidX: 200...340) }
        XCTAssertTrue(m.isUsable); XCTAssertEqual(m.limit, 5.4, accuracy: 1e-9)
        XCTAssertLessThan(with(frame(0, 0)) { m.displacement($0) }!, 1)
        XCTAssertEqual(with(frame(4, -6)) { m.displacement($0) }!, 52.0.squareRoot(), accuracy: 1)
        let flat = with([UInt8](repeating: 120, count: w * h)) { BackgroundMonitor($0, avoidX: 200...340) }
        XCTAssertFalse(flat.isUsable); XCTAssertNil(with(frame(0, 0)) { flat.displacement($0) })
    }

    func testEditingFlow() {
        var s = Script(); s.hold(1); for p in [1.0, 0.95, 0.9, 0.85, 0.8] { s.half(1, distance: -0.45); s.lift(peak: p); s.hold(0.6) }; s.hold(0.5)
        let samples = Synthetic.samples(s.motion()), (e, _) = Synthetic.run(samples, SetConfiguration(order: .eccentricFirst))
        let full = SetSummary(reps: e.reps, lossMetric: .mcv)
        XCTAssertEqual(full.countedReps, 5); XCTAssertEqual(full.velocityLosses.first!, 0)
        let deleted = RepEditing.setDeleted(true, e.reps[2].id, in: e.reps), d = SetSummary(reps: deleted, lossMetric: .mcv)
        XCTAssertEqual(d.countedReps, 4); XCTAssertNil(d.velocityLosses[2]); XCTAssertEqual(d.lastVelocityLoss, full.lastVelocityLoss)
        XCTAssertEqual(SetSummary(reps: RepEditing.setDeleted(false, e.reps[2].id, in: deleted), lossMetric: .mcv), full)
        let cut = RepEditing.excludeFrom(e.reps[3].id, in: e.reps)
        XCTAssertEqual(SetSummary(reps: cut, lossMetric: .mcv).countedReps, 3); XCTAssertEqual(cut.filter { $0.exclusion == .outsideSet }.count, 2)
        // 首次删除最快的一次后，VL 按剩余动作重算。
        XCTAssertLessThan(SetSummary(reps: RepEditing.setDeleted(true, e.reps[0].id, in: e.reps), lossMetric: .mcv).maximumVelocityLoss!, full.maximumVelocityLoss!)
        let analyzer = TraceAnalyzer(samples: samples, tier: .fps60, staticNoise: 0)
        let again = analyzer.resettle(roughly: e.reps[1].movementStart!...(e.reps[1].coarseEnd! + 0.1), order: .eccentricFirst)
        XCTAssertEqual(RepEditing.conflicts(again, in: e.reps), [e.reps[1].id])
        XCTAssertEqual(RepEditing.insert(again, in: deleted).firstIndex { $0.id == again.id }, 2)
        XCTAssertEqual(RepEditing.insert(RepResult(source: .countOnly, status: .countOnly), in: e.reps).last?.status, .countOnly)
    }

    func testMergeSplitRep() {
        // 先向心、无历史：中段停顿 0.4 s 被拆开时，合并后从原始轨迹得到完整行程。
        var s = Script(); s.hold(1); s.half(0.8, distance: 0.3); s.hold(0.4); s.half(0.8, distance: 0.2); s.hold(1)
        let samples = Synthetic.samples(s.motion()), a = TraceAnalyzer(samples: samples, tier: .fps60, staticNoise: 0)
        let first = a.resettle(roughly: 0.9...1.9, order: .concentricFirst), second = a.resettle(roughly: 2.1...3.2, order: .concentricFirst)
        XCTAssertEqual(first.settlement!.rom, 0.3, accuracy: 0.01)
        let merged = RepEditing.merge(first.id, with: second.id, in: [first, second], analyzer: a, order: .concentricFirst)
        XCTAssertEqual(merged.count, 3); XCTAssertEqual(SetSummary(reps: merged, lossMetric: .mcv).countedReps, 1)
        XCTAssertEqual(merged[2].settlement!.rom, 0.5, accuracy: 0.01)
    }

    func testBoundaryComparison() {
        var s = Script(); s.hold(1); s.half(1, distance: -0.45); s.hold(0.4); s.lift(peak: 0.5, q: 2); s.hold(1); s.half(1, distance: -0.4); s.hold(0.5)
        let samples = Synthetic.samples(s.motion()), (e, _) = Synthetic.run(samples, SetConfiguration(order: .eccentricFirst))
        let c = BoundaryComparison(rep: e.reps[0], analyzer: TraceAnalyzer(samples: samples, tier: .fps60, staticNoise: 0))!
        XCTAssertGreaterThan(c.differencePercent, 5); XCTAssertLessThan(c.differencePercent, 30)
    }

    func testHistoryHelpers() {
        XCTAssertNil(History.medianROM([])); XCTAssertEqual(History.medianROM([0.5, 0.52, 0.48]), 0.5)
        XCTAssertEqual(History.day(Date(timeIntervalSince1970: 1798646940), timeZone: TimeZone(identifier: "Asia/Shanghai")!), "2026-12-31")
    }
}
