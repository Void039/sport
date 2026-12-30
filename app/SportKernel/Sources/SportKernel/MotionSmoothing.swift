import Foundation

/// 1-Euro 滤波，仅供 HUD 和粗触发，不参与结算。
struct OneEuroFilter: Sendable {
    var minimumCutoff = 4.0
    var beta = 6.0
    private var last: Double?
    private(set) var rate = 0.0

    init() {}

    private func alpha(_ cutoff: Double, _ dt: Double) -> Double { 1 / (1 + 1 / (2 * .pi * cutoff * dt)) }

    /// 返回平滑后的位置；`rate` 更新为平滑速度。
    mutating func filter(_ x: Double, dt: Double?) -> Double {
        guard let prev = last, let dt, dt > 0 else { last = x; rate = 0; return x }
        let a = alpha(minimumCutoff + beta * abs(rate), dt)
        let next = prev + a * (x - prev)
        rate = (next - prev) / dt
        last = next
        return next
    }
}

/// 失锁后的短时常加速度外推，只供定位和 HUD。
public struct ShortTermPredictor: Sendable {
    private var history: [(t: Double, x: Double, y: Double)] = []
    public init() {}

    public mutating func observe(t: Double, x: Double, y: Double) {
        history.append((t, x, y))
        if history.count > 7 { history.removeFirst() }
    }
    public mutating func reset() { history.removeAll() }

    public func predict(at t: Double, limit: Double = AlgorithmConfig.current.predictionSeconds) -> (x: Double, y: Double)? {
        guard history.count >= 5, let last = history.last, t - last.t <= limit + Tolerance.time else { return nil }
        // 最近几帧的二次最小二乘，时间以最后一帧为零点。
        func fit(_ f: (Int) -> Double) -> Double? {
            var m = [[Double]](repeating: [0, 0, 0, 0], count: 3)
            for i in history.indices {
                let u = history[i].t - last.t, p = [1, u, u * u]
                for r in 0..<3 { for c in 0..<3 { m[r][c] += p[r] * p[c] }; m[r][3] += p[r] * f(i) }
            }
            guard let s = LinearSystem.solve(m) else { return nil }
            let u = t - last.t
            return s[0] + s[1] * u + s[2] * u * u
        }
        guard let x = fit({ history[$0].x }), let y = fit({ history[$0].y }) else { return nil }
        return (x, y)
    }
}

enum LinearSystem {
    /// 列主元高斯消元。输入为增广矩阵，奇异时返回 nil。
    static func solve(_ input: [[Double]]) -> [Double]? {
        var m = input
        let n = m.count
        for c in 0..<n {
            let p = (c..<n).max { abs(m[$0][c]) < abs(m[$1][c]) }!
            guard abs(m[p][c]) > 1e-14 else { return nil }
            m.swapAt(c, p)
            for r in 0..<n where r != c {
                let f = m[r][c] / m[c][c]
                if f != 0 { for k in c...n { m[r][k] -= f * m[c][k] } }
            }
        }
        return (0..<n).map { m[$0][n] / m[$0][$0] }
    }
}

/// 可信时钟。任何不合格帧都进入失锁，连续两帧合格才恢复；超过 0.5 s 只告警一次。
public struct LockMonitor: Sendable {
    public private(set) var lastTrusted: Double
    public private(set) var isLost = false
    public private(set) var hasAlerted = false
    private var candidates = 0
    private let limit: Double

    public init(start: Double, config: AlgorithmConfig = .current) {
        lastTrusted = start
        limit = config.lockLossSeconds
    }

    public enum Outcome: Sendable, Equatable { case trusted, reacquired, candidate, lost }

    /// 看门计时。超过门限返回 true 一次，重捕后才可再次触发。
    public mutating func tick(_ now: Double) -> Bool {
        guard !hasAlerted, now - lastTrusted > limit + Tolerance.time else { return false }
        hasAlerted = true
        isLost = true
        return true
    }

    public mutating func observe(_ now: Double, qualified: Bool) -> Outcome {
        guard qualified else {
            candidates = 0
            isLost = true
            return .lost
        }
        if !isLost { lastTrusted = now; return .trusted }
        candidates += 1
        guard candidates >= 2 else { return .candidate }
        candidates = 0
        isLost = false
        hasAlerted = false
        lastTrusted = now
        return .reacquired
    }
}
