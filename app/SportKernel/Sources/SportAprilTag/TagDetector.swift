import CAprilTag
import Foundation
import SportKernel

public struct TagDetection: Sendable, Equatable {
    public var id: Int
    public var decisionMargin: Double
    /// 左上、右上、右下、左下。
    public var corners: [Vector2]
}

/// tag16h5 检测器。不是线程安全的，只能在同一个采集队列里使用。
public final class TagDetector {
    private let handle: OpaquePointer

    public init?(threads: Int = 1, decimate: Double = 1) {
        guard let h = sk_tag_detector_create(Int32(threads), Float(decimate)) else { return nil }
        handle = h
    }
    deinit { sk_tag_detector_destroy(handle) }

    public func detect(_ image: GrayImage) -> [TagDetection] {
        var out = [sk_tag_detection](repeating: sk_tag_detection(), count: 16)
        let n = sk_tag_detect(handle, image.base, Int32(image.width), Int32(image.height), Int32(image.rowBytes), &out, 16)
        return out.prefix(Int(n)).map { d in
            let c = d.corners
            return TagDetection(id: Int(d.id), decisionMargin: Double(d.decision_margin),
                                corners: [Vector2(c.0, c.1), Vector2(c.2, c.3), Vector2(c.4, c.5), Vector2(c.6, c.7)])
        }
    }

    /// 标签的 8×8 黑白格，供打印。
    public static func pattern(id: Int) -> [[Bool]]? {
        var cells = [UInt8](repeating: 0, count: 64)
        guard sk_tag_render(Int32(id), &cells) == 1 else { return nil }
        return (0..<8).map { y in (0..<8).map { x in cells[y * 8 + x] == 0 } }
    }
}

/// 贴纸对照模式的逐帧追踪。只作工程对照，不能作为精度验收的独立参考。
public struct TagTracker {
    public let snapshot: CalibrationSnapshot
    public let expectedID: Int
    public var calibrationIndex: Int
    public var minimumMargin = 20.0
    private let detector: TagDetector
    private var predictor = ShortTermPredictor()
    private var last: Vector2

    public init(snapshot: CalibrationSnapshot, expectedID: Int, detector: TagDetector, calibrationIndex: Int = 0) {
        self.snapshot = snapshot
        self.expectedID = expectedID
        self.detector = detector
        self.calibrationIndex = calibrationIndex
        last = snapshot.origin
    }

    /// 从当前位置重新开始计时，用于预览转录制。
    public func restarted() -> TagTracker {
        var n = self
        n.predictor.reset()
        return n
    }

    public mutating func process(_ image: GrayImage, time: SampleTime) -> TrackSample {
        let t = time.seconds, predicted = predictor.predict(at: t)
        let size = snapshot.physicalSize / snapshot.metersPerPixel
        let near = predicted.map { Vector2($0.x, $0.y) } ?? last
        // 正确 ID、边长足够、外观可信、离预测位置不超过合理距离。
        let hit = detector.detect(image)
            .filter { $0.id == expectedID && $0.decisionMargin >= minimumMargin && TagCalibration.shortestEdge($0.corners) >= TagCalibration.minimumEdgePixels }
            .map { (tag: $0, center: TagCalibration.center($0.corners)) }
            .min { Vector2($0.center.x - near.x, $0.center.y - near.y).length < Vector2($1.center.x - near.x, $1.center.y - near.y).length }
        guard let hit, predicted == nil || Vector2(hit.center.x - near.x, hit.center.y - near.y).length < 2 * size else {
            return TrackSample(time: time, state: predicted == nil ? .missing : .predicted, pixelX: predicted?.x, pixelY: predicted?.y,
                               calibration: calibrationIndex, flags: .noDetection)
        }
        last = hit.center
        predictor.observe(t: t, x: hit.center.x, y: hit.center.y)
        let m = snapshot.meters(hit.center)
        return TrackSample(time: time, state: .measured, pixelX: hit.center.x, pixelY: hit.center.y, x: m.x, y: m.y,
                           confidence: min(1, hit.tag.decisionMargin / 60), calibration: calibrationIndex)
    }
}
