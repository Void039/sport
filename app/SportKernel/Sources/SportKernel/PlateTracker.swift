import Foundation

/// 片面追踪。预测只决定搜索位置，正式位置一律来自外圆拟合。
public struct PlateTracker: Sendable {
    public private(set) var snapshot: CalibrationSnapshot
    public var calibrationIndex: Int
    private let reference: PlateOutline
    private let locator = PlateLocator()
    private var predictor = ShortTermPredictor()
    private var lastOutline: PlateOutline
    private var driftSince: Double?
    /// 直径相对标定漂移超过 3% 并持续 100 ms，说明手机或标定平面动过。
    public private(set) var hasScaleDrift = false

    public init?(snapshot: CalibrationSnapshot, calibrationIndex: Int = 0) {
        guard let o = snapshot.outline else { return nil }
        self.snapshot = snapshot
        self.calibrationIndex = calibrationIndex
        reference = o
        lastOutline = o
    }

    /// 从当前找到的位置重新开始计时。预览转录制时原点会变，旧的预测时间不能沿用。
    public func restarted() -> PlateTracker {
        var n = self
        n.predictor.reset()
        n.driftSince = nil
        return n
    }

    /// 最近一次可信的外圆。
    public var currentOutline: PlateOutline { lastOutline }

    /// - Parameter hint: 外部追踪器（Vision）给出的大致中心，只用于失锁后找回。
    public mutating func process(_ image: GrayImage, time: SampleTime, hint: Vector2? = nil, isMoving: Bool = false) -> TrackSample {
        let t = time.seconds, predicted = predictor.predict(at: t)
        var guesses: [(Vector2, Double)] = []
        if let p = predicted { guesses.append((Vector2(p.x, p.y), 0.10)) } else { guesses.append((Vector2(lastOutline.cx, lastOutline.cy), 0.16)) }
        if let hint { guesses.append((hint, 0.22)) }
        var best: PlateFit?
        for (c, reach) in guesses {
            let g = PlateOutline(cx: c.x, cy: c.y, radius: reference.radius, c2: reference.c2, s2: reference.s2)
            if let f = locator.fit(image, guess: g, reach: reach, fixedShape: true), f.inlierFraction > (best?.inlierFraction ?? 0) { best = f }
            if let b = best, isAcceptable(b) { break }
        }
        guard let f = best else { return miss(time, predicted, .noDetection) }
        let drifting = abs(f.diameterRatio * 1 - 1) > 0.03
        driftSince = drifting ? (driftSince ?? t) : nil
        if let d = driftSince, t - d >= 0.1 - 1e-9 { hasScaleDrift = true }
        guard isAcceptable(f), !drifting else { return miss(time, predicted, f.inlierFraction < 0.5 ? .lowConfidence : .geometryRejected, confidence: f.inlierFraction) }
        lastOutline = f.outline
        predictor.observe(t: t, x: f.outline.cx, y: f.outline.cy)
        let m = snapshot.meters(Vector2(f.outline.cx, f.outline.cy))
        return TrackSample(time: time, state: .measured, pixelX: f.outline.cx, pixelY: f.outline.cy, x: m.x, y: m.y, confidence: f.inlierFraction,
                           calibration: calibrationIndex, flags: isMoving ? .cameraMoved : [])
    }

    /// 没有收到画面的时刻。
    public mutating func missing(at time: SampleTime) -> TrackSample { miss(time, predictor.predict(at: time.seconds), .droppedFrame) }

    private func isAcceptable(_ f: PlateFit) -> Bool {
        f.inlierFraction >= AlgorithmConfig.current.trustConfidence && f.quadrants >= 3 && f.rms <= max(0.01 * 2 * reference.radius, 1)
    }

    private func miss(_ time: SampleTime, _ p: (x: Double, y: Double)?, _ flag: QualityFlags, confidence: Double? = nil) -> TrackSample {
        TrackSample(time: time, state: p == nil ? .missing : .predicted, pixelX: p?.x, pixelY: p?.y, confidence: confidence, calibration: calibrationIndex, flags: flag)
    }
}
