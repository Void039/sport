import Foundation

public enum PropulsionBranch: String, Sendable, Codable, CaseIterable {
    /// 峰值后出现可信失重，推进终点取入阈时刻。
    case propulsive
    /// 没有可信失重，推进段等于整个向心段。
    case fallback
    /// 落入不确定带，或位移噪声超限。MPV 留空。
    case uncertain
    /// 峰值速度低于 0.50 m/s，按 MCV 口径。
    case lowSpeed
}

public enum MetricQuality: String, Sendable, Codable { case valid, degraded, missing }

public struct ManualBounds: Sendable, Codable, Equatable {
    public var start: Double
    public var end: Double
    /// 奥举需要用户另标推进终点才有 MPV。
    public var propulsionEnd: Double?
    public var isOlympic: Bool

    public init(start: Double, end: Double, propulsionEnd: Double? = nil, isOlympic: Bool = false) {
        self.start = start
        self.end = end
        self.propulsionEnd = propulsionEnd
        self.isOlympic = isOlympic
    }
}

public enum SettlementFailure: String, Error, Sendable, Codable {
    case notEnoughSamples, noStartCrossing, noEndCrossing, nonPositiveDuration, nonPositiveVelocity
}

/// 一次向心动作的结算结果。时间单位为秒，相对整组首帧。
public struct Settlement: Sendable, Equatable, Codable {
    public var start: Double
    public var end: Double
    public var propulsionEnd: Double?
    public var firstPeakTime: Double
    public var peakTime: Double
    /// 奥举人工标定时不输出 MCV。
    public var mcv: Double?
    public var mpv: Double?
    public var pcv: Double
    public var rom: Double
    public var branch: PropulsionBranch
    public var minimumAcceleration: Double?
    public var positionNoise: Double
    /// 位移噪声超限时为空。
    public var band: Double?
    public var duration: Double { end - start }
    public var mpvQuality: MetricQuality { mpv == nil ? .degraded : .valid }
}

/// 60 Hz 网格上的一段滤波窗口。`firstIndex` 是整组网格序号，不随窗口另起相位。
public struct GridWindow: Sendable, Equatable {
    public var firstIndex: Int
    public var y: [Double]
    public var hz: Int
    public init(firstIndex: Int, y: [Double], hz: Int = 60) {
        self.firstIndex = firstIndex
        self.y = y
        self.hz = hz
    }
    public func time(_ i: Int) -> Double { Double(firstIndex + i) / Double(hz) }
}

public struct SettlementEngine: Sendable {
    public var config: AlgorithmConfig
    public init(config: AlgorithmConfig = .current) { self.config = config }

    /// 不确定带宽。位移噪声超过上限时返回 nil，表示该次不输出 MPV。
    public func band(positionNoise s: Double) -> Double? {
        s > config.maximumPositionNoise ? nil : max(config.minimumBand, config.bandMultiplier * SignalChain.accelerationNoiseGain * s)
    }

    /// 突出量不足的局部极大值不算首峰；没有合格者取全段最大值。
    func firstPeak(_ v: [Double], _ from: Int, _ to: Int) -> Int {
        var top = from
        for j in from...to where v[j] > v[top] { top = j }
        guard from + 1 < top else { return top }
        for j in (from + 1)..<top where v[j] > v[j - 1] && v[j] >= v[j + 1] {
            var low = v[j], q = j + 1
            while q <= to, v[q] <= v[j] { low = min(low, v[q]); q += 1 }
            if v[j] - low >= config.peakProminence { return j }
        }
        return top
    }

    /// - Parameters:
    ///   - startHint: 粗起点，实时分段进入向心的时刻。
    ///   - endHint: 粗终点，向心后速度首次降到阈值的时刻。
    ///   - staticNoise: 静置窗得到的位移噪声下限。
    ///   - manual: 人工边界。给定后不移动，只做校验。
    public func settle(_ window: GridWindow, startHint: Double, endHint: Double,
                       staticNoise: Double = 0, manual: ManualBounds? = nil) throws(SettlementFailure) -> Settlement {
        let y = window.y, n = y.count, step = 1 / Double(window.hz), thr = config.velocityThreshold
        guard let yf = SignalChain.zeroPhaseLowpass(y, pad: config.padFrames) else { throw .notEnoughSamples }
        let v = SignalChain.velocity(yf, step: step), a = SignalChain.acceleration(yf, step: step)
        let t0 = window.time(0)
        func time(_ j: Int) -> Double { window.time(j) }
        func crossing(_ j: Int) -> Double { time(j) + step * (thr - v[j]) / (v[j + 1] - v[j]) }
        func at(_ t: Double) -> Double {
            let q = (t - t0) / step
            let i = min(n - 2, max(0, Int((q + 1e-9).rounded(.down))))
            return yf[i] + (q - Double(i)) * (yf[i + 1] - yf[i])
        }

        var ts: Double?, te: Double?
        if let m = manual {
            guard m.start >= t0, m.end <= time(n - 1) else { throw .notEnoughSamples }
            ts = m.start
            te = m.end
        } else {
            var j = min(n - 3, Int(((startHint - t0) / step + 1e-9).rounded(.down)))
            while j >= 1, time(j) >= startHint - config.startSearchSeconds, ts == nil {
                if v[j] <= thr, v[j + 1] > thr { ts = crossing(j) }
                j -= 1
            }
            let reach = Double(config.tailFrames) * step + Tolerance.time
            if n > 3 {
                for j in 1..<(n - 2) where v[j] > thr && v[j + 1] <= thr {
                    let t = crossing(j)
                    if abs(t - endHint) <= reach, te == nil || abs(t - endHint) < abs(te! - endHint) { te = t }
                }
            }
        }
        guard let ts else { throw .noStartCrossing }
        guard let te else { throw .noEndCrossing }
        guard te > ts else { throw .nonPositiveDuration }

        // 位移噪声：静置值与运动段滤波残差中较大者。
        var residual: [Double] = []
        for j in 1..<(n - 1) where abs(v[j]) > thr { residual.append(y[j] - yf[j]) }
        let fromResidual = residual.count >= config.minimumResidualSamples
            ? Stats.populationSD(residual) / SignalChain.residualNoiseRatio : 0
        let sigma = max(staticNoise, fromResidual)
        let delta = band(positionNoise: sigma)

        let from = max(1, Int(((ts - t0) / step - 1e-9).rounded(.up)))
        let to = min(n - 2, Int(((te - t0) / step + 1e-9).rounded(.down)))
        guard from <= to else { throw .nonPositiveDuration }
        var top = from
        for j in from...to where v[j] > v[top] { top = j }
        let pcv = v[top], rom = at(te) - at(ts), mcv = rom / (te - ts)
        guard pcv.isFinite, mcv.isFinite else { throw .nonPositiveVelocity }
        guard pcv > 0, mcv > 0 else { throw .nonPositiveVelocity }
        let peak = firstPeak(v, from, to)

        var out = Settlement(start: ts, end: te, propulsionEnd: nil, firstPeakTime: time(peak), peakTime: time(top),
                             mcv: mcv, mpv: nil, pcv: pcv, rom: rom, branch: .uncertain,
                             minimumAcceleration: nil, positionNoise: sigma, band: delta)

        if let m = manual, m.isOlympic || m.propulsionEnd != nil {
            // 奥举只给 PCV 和 ROM；另标推进终点后才有 MPV。
            if m.isOlympic { out.mcv = nil }
            if let tp = m.propulsionEnd {
                guard tp > ts, tp <= te else { throw .nonPositiveDuration }
                out.propulsionEnd = tp
                out.mpv = (at(tp) - at(ts)) / (tp - ts)
                out.branch = .propulsive
            }
            return out
        }
        guard let delta else { return out }
        if pcv < config.lowSpeedPeak {
            out.branch = .lowSpeed
            out.propulsionEnd = te
            out.mpv = mcv
            return out
        }
        var k = peak
        for j in peak...to where a[j] < a[k] { k = j }
        let aMin = a[k]
        out.minimumAcceleration = aMin
        if aMin >= -standardGravity {
            out.branch = .fallback
            out.propulsionEnd = te
            out.mpv = mcv
        } else if aMin < -standardGravity - delta {
            var s = k
            while s - 1 >= 1, a[s - 1] < -standardGravity { s -= 1 }
            guard s - 1 >= 1 else { return out }
            let tp = time(s - 1) + step * (-standardGravity - a[s - 1]) / (a[s] - a[s - 1])
            guard tp > ts else { return out }
            out.branch = .propulsive
            out.propulsionEnd = tp
            out.mpv = (at(tp) - at(ts)) / (tp - ts)
        }
        return out
    }
}
