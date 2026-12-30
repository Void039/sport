import Foundation

/// 复核用。从整组原始轨迹重建可信段，按用户给的区间重新结算。
public struct TraceAnalyzer: Sendable {
    public struct Segment: Sendable, Equatable {
        public var range: Range<Int>
        public var recalibrated: Bool
    }

    public let config: AlgorithmConfig
    public let tier: FrameRateTier
    public let staticNoise: Double
    public private(set) var times: [Double] = []
    public private(set) var heights: [Double] = []
    public private(set) var segments: [Segment] = []
    private var gaps: [Gap] = []

    public init(samples: [TrackSample], tier: FrameRateTier, staticNoise: Double, config: AlgorithmConfig = .current) {
        self.config = config
        self.tier = tier
        self.staticNoise = staticNoise
        guard let first = samples.first else { return }
        var lock = LockMonitor(start: first.time.seconds, config: config), calibration: Int?, start = 0, recalibrated = false
        let rule = GapRule(period: 1 / Double(tier.rawValue), limit: config.maximumInterpolatedGap)
        for s in samples {
            let t = s.time.seconds, ok = s.state.isTrusted && s.x != nil && s.y != nil
            _ = lock.tick(t)
            switch lock.observe(t, qualified: ok) {
            case .lost, .candidate: continue
            case .trusted, .reacquired: break
            }
            if let last = times.last {
                guard t > last else { continue }
                let changed = s.calibration != calibration
                if changed || rule.isGap(t - last) {
                    let long = changed || rule.isTooLong(t - last)
                    gaps.append(Gap(start: last, end: t, tooLong: long))
                    if long {
                        segments.append(Segment(range: start..<times.count, recalibrated: recalibrated))
                        start = times.count
                        recalibrated = changed
                    }
                }
            }
            calibration = s.calibration
            times.append(t)
            heights.append(s.y!)
        }
        if start < times.count { segments.append(Segment(range: start..<times.count, recalibrated: recalibrated)) }
    }

    private func segment(containing t: Double) -> Segment? {
        segments.last { times[$0.range.lowerBound] <= t && t <= times[$0.range.upperBound - 1] }
    }

    /// 用户拖选一个大致区间，自动在其中找最低点到最高点的向心段。
    public func resettle(roughly interval: ClosedRange<Double>, order: MovementOrder, id: UUID = UUID()) -> RepResult {
        var rep = RepResult(id: id, source: .manualRecut, status: .needsReview, movementStart: interval.lowerBound,
                            isManuallyEdited: true, algorithmVersion: config.version)
        let resampler = GridResampler(tier: tier, gridHz: config.gridHz)
        guard let seg = segment(containing: interval.lowerBound) else { rep.issues = [.trackingGap]; return rep }
        let ts = times[seg.range], ys = heights[seg.range]
        let limit = GridResampler.lastIndex(coarseEnd: interval.upperBound, tail: config.tailFrames, hz: config.gridHz)
        let last = min(limit, Int((ts.last! * Double(config.gridHz) + 1e-9).rounded(.down)))
        guard let w = resampler.window(times: ts, values: ys, lastIndex: last), let yf = SignalChain.zeroPhaseLowpass(w.y, pad: config.padFrames) else {
            rep.issues = [.notEnoughSamples]
            return rep
        }
        let v = SignalChain.velocity(yf, step: 1 / Double(w.hz))
        let inside = yf.indices.filter { w.time($0) >= interval.lowerBound - 1e-9 && w.time($0) <= interval.upperBound + 1e-9 && $0 >= 1 && $0 < yf.count - 1 }
        guard inside.count >= 5 else { rep.issues = [.invalidInterval]; return rep }
        // 升幅最大的“最低点 → 之后最高点”。
        var low = inside[0], best = (low: low, top: low, rise: 0.0)
        for i in inside {
            if yf[i] < yf[low] { low = i }
            if yf[i] - yf[low] > best.rise { best = (low, i, yf[i] - yf[low]) }
        }
        let thr = config.velocityThreshold
        guard best.rise > 0.02,
              let up = (max(best.low - 1, 1)..<best.top).first(where: { v[$0] <= thr && v[$0 + 1] > thr }) ?? (v[best.low] > thr ? best.low : nil),
              let down = (up..<min(best.top + config.tailFrames, yf.count - 2)).last(where: { v[$0] > thr && v[$0 + 1] <= thr }) else {
            rep.issues = [.invalidInterval]
            return rep
        }
        rep.coarseStart = w.time(up) + 2 / Double(w.hz)
        rep.coarseEnd = w.time(down) + (thr - v[down]) / (v[down + 1] - v[down]) / Double(w.hz)
        if order == .eccentricFirst { rep.movementStart = min(interval.lowerBound, w.time(best.low)) } else { rep.movementStart = w.time(up) }
        finish(&rep, segment: seg, resampler: resampler, manual: nil)
        return rep
    }

    /// 用户逐帧给定的边界，不自动移动。奥举只能走这条路。
    public func resettle(exactly bounds: ManualBounds, id: UUID = UUID()) -> RepResult {
        var rep = RepResult(id: id, source: .manualRecut, status: .needsReview, movementStart: bounds.start, coarseStart: bounds.start,
                            coarseEnd: bounds.end, isManuallyEdited: true, algorithmVersion: config.version)
        guard bounds.end > bounds.start else { rep.issues = [.invalidInterval]; return rep }
        guard let seg = segment(containing: bounds.start) else { rep.issues = [.trackingGap]; return rep }
        finish(&rep, segment: seg, resampler: GridResampler(tier: tier, gridHz: config.gridHz), manual: bounds)
        return rep
    }

    private func finish(_ rep: inout RepResult, segment: Segment, resampler: GridResampler, manual: ManualBounds?) {
        let view = SegmentView(times: times[segment.range], ys: heights[segment.range], gaps: gaps, recalibrated: segment.recalibrated)
        RepSettler(settler: SettlementEngine(config: config), resampler: resampler, staticNoise: staticNoise)
            .settle(&rep, in: view, lastIndex: GridResampler.lastIndex(coarseEnd: rep.coarseEnd!, tail: config.tailFrames, hz: config.gridHz), manual: manual)
    }
}
