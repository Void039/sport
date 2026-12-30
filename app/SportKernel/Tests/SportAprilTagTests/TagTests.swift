import SportKernel
import XCTest
@testable import SportAprilTag

final class TagTests: XCTestCase {
    func image(id: Int, cell: Double, cx: Double, cy: Double, width: Int = 480, height: Int = 640) -> [UInt8] {
        let p = TagDetector.pattern(id: id)!
        return (0..<(width * height)).map { i in
            // 4×4 超采样抗锯齿。
            var s = 0.0
            for u in 0..<4 { for v in 0..<4 {
                let x = (Double(i % width) + (Double(u) + 0.5) / 4 - cx) / cell + 4, y = (Double(i / width) + (Double(v) + 0.5) / 4 - cy) / cell + 4
                s += x >= 0 && y >= 0 && x < 8 && y < 8 ? (p[Int(y)][Int(x)] ? 20 : 230) : 128
            } }
            return UInt8(s / 16)
        }
    }

    func testDetectsCornersInOrder() {
        let d = TagDetector()!, px = image(id: 3, cell: 8, cx: 240.25, cy: 300.5)
        let found = px.withUnsafeBufferPointer { d.detect(GrayImage(base: $0.baseAddress!, width: 480, height: 640, rowBytes: 480)) }
        guard let t = found.first(where: { $0.id == 3 }) else { return XCTFail("未检出 \(found)") }
        // 检测边为 6 格。
        let half = 3 * 8.0, expected = [(-half, -half), (half, -half), (half, half), (-half, half)]
        for (c, e) in zip(t.corners, expected) { XCTAssertEqual(c.x, 240.25 + e.0, accuracy: 0.6); XCTAssertEqual(c.y, 300.5 + e.1, accuracy: 0.6) }
        XCTAssertEqual(TagCalibration.shortestEdge(t.corners), 48, accuracy: 0.8)
        XCTAssertNil(TagDetector.pattern(id: 999))
    }

    func testTrackerFollowsVerticalMotion() {
        let d = TagDetector()!
        func corners(_ cy: Double) -> [Vector2] {
            let px = image(id: 0, cell: 6, cx: 240, cy: cy)
            return px.withUnsafeBufferPointer { d.detect(GrayImage(base: $0.baseAddress!, width: 480, height: 640, rowBytes: 480)) }.first { $0.id == 0 }!.corners
        }
        let still = corners(400)
        guard case .success(let snap) = TagCalibration.make(frames: [[Vector2]](repeating: still, count: 15), edge: 0.06, up: Vector2(0, -1), knownDistances: []) else { return XCTFail() }
        var tracker = TagTracker(snapshot: snap, expectedID: 0, detector: d)
        for (i, dy) in [0.0, 6, 14, 24, 36].enumerated() {
            let px = image(id: 0, cell: 6, cx: 240, cy: 400 - dy)
            let s = px.withUnsafeBufferPointer { tracker.process(GrayImage(base: $0.baseAddress!, width: 480, height: 640, rowBytes: 480), time: SampleTime(tick: Int64(i), timescale: 60)) }
            XCTAssertEqual(s.state, .measured)
            XCTAssertEqual(s.y ?? -1, dy * 0.06 / 36, accuracy: 0.0008)
        }
        let blank = [UInt8](repeating: 128, count: 480 * 640)
        let miss = blank.withUnsafeBufferPointer { tracker.process(GrayImage(base: $0.baseAddress!, width: 480, height: 640, rowBytes: 480), time: SampleTime(tick: 5, timescale: 60)) }
        XCTAssertFalse(miss.state.isTrusted); XCTAssertNil(miss.y)
    }
}
