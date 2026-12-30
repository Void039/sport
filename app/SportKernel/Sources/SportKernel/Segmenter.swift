import Foundation

public enum MovementOrder: String, Sendable, Codable, CaseIterable { case eccentricFirst, concentricFirst, olympic }

/// 实时分段（技术规范 §2.1 第 3 节状态表）。只提出候选，不计算正式速度。
struct Segmenter: Sendable {
    enum Phase: String, Sendable { case waiting, ready, eccentric, concentric, stalled, lowering }

    struct Candidate: Sendable, Equatable {
        var movementStart: Double
        /// 粗起点：判定进入向心的时刻。
        var coarseStart: Double
        /// 粗终点：速度首次降到 0.04 m/s 的时刻。
        var coarseEnd: Double
        var bottomPause: Double
    }

    enum Event: Sendable, Equatable {
        case baseline
        case walked
        case concentricStarted
        case candidate(Candidate)
        /// 没有历史行程的首次动作结算后又继续上行，须撤回合并。
        case resumed
        case incomplete(Candidate)
    }

    let order: MovementOrder
    let minimumROM: Double
    let historyROM: Double?
    let config: AlgorithmConfig
    /// 中段停顿低于这一高度时视为预紧或底部微动，不算进入向心。
    static let stallMinimumRise = 0.05

    private(set) var phase = Phase.waiting
    private var confirmedROMs: [Double] = []

    private var stillSince: Double?
    private var walkSince: Double?
    private var upSince: Double?
    private var downSince: Double?
    private var slowSince: Double?
    private var pauseSince: Double?
    private var baseX = 0.0
    private var topY = 0.0
    private var bottomY = 0.0
    private var movementStart = 0.0
    private var coarseStart = 0.0
    private var pause = 0.0
    private var lockedY = 0.0
    private var lockedROM = 0.0
    private var canResume = false
    /// 最近 0.4 s 的原始样本，用于无滞后地回定粗终点。
    private var recent: [(t: Double, y: Double)] = []

    init(order: MovementOrder, minimumROM: Double, historyROM: Double?, config: AlgorithmConfig) {
        self.order = order
        self.minimumROM = minimumROM
        self.historyROM = historyROM
        self.config = config
    }

    var isInRep: Bool { phase == .concentric || phase == .stalled }
    var currentCandidate: Candidate { Candidate(movementStart: movementStart, coarseStart: coarseStart, coarseEnd: recent.last?.t ?? coarseStart, bottomPause: pause) }

    mutating func confirm(rom: Double) { confirmedROMs.append(rom) }
    mutating func withdrawLast() { if !confirmedROMs.isEmpty { confirmedROMs.removeLast() } }

    mutating func reset() {
        phase = .waiting
        stillSince = nil; walkSince = nil; upSince = nil; downSince = nil; slowSince = nil; pauseSince = nil
        canResume = false
        recent.removeAll()
    }

    /// 到达顶端所需的行程。没有参考时返回 nil。
    private var requiredROM: Double? {
        if order == .eccentricFirst { return config.topFraction * (topY - bottomY) }
        if !confirmedROMs.isEmpty { return config.topFraction * Stats.median(confirmedROMs) }
        return historyROM.map { config.topFraction * $0 }
    }

    private func held(_ since: Double?, _ now: Double, _ duration: Double) -> Bool {
        guard let since else { return false }
        return now - since >= duration - 1e-9
    }

    mutating func process(t: Double, x: Double, y: Double, rawY: Double, vx: Double, vy: Double) -> [Event] {
        recent.append((t, rawY))
        while let f = recent.first, t - f.t > 0.4 { recent.removeFirst() }
        var events: [Event] = []
        let speed = (vx * vx + vy * vy).squareRoot()
        stillSince = speed < config.stillSpeed ? (stillSince ?? t) : nil
        upSince = vy > config.moveSpeed ? (upSince ?? t) : nil
        downSince = vy < -config.moveSpeed ? (downSince ?? t) : nil

        switch phase {
        case .waiting:
            if held(stillSince, t, config.stillSeconds) {
                baseX = x; topY = y; bottomY = y
                phase = .ready
                walkSince = nil
                events.append(.baseline)
            }

        case .ready, .eccentric:
            // 静止优先于走步。
            let sideways = abs(vx) > abs(vy) && abs(vx) >= config.walkSpeed
            walkSince = stillSince == nil && sideways ? (walkSince ?? t) : nil
            if stillSince == nil, abs(x - baseX) > config.walkDisplacement || held(walkSince, t, config.walkSeconds) {
                reset()
                events.append(.walked)
                return events
            }
            if phase == .ready {
                topY = max(topY, y)
                bottomY = order == .concentricFirst && vy <= config.stillSpeed ? y : min(bottomY, y)
                if order == .eccentricFirst, held(downSince, t, config.moveSeconds) {
                    phase = .eccentric
                    movementStart = downSince!
                    bottomY = y; pause = 0; pauseSince = nil
                } else if order == .concentricFirst, held(upSince, t, config.moveSeconds) {
                    movementStart = upSince!
                    pause = 0
                    beginConcentric(t, &events)
                }
            } else {
                bottomY = min(bottomY, y)
                pauseSince = abs(vy) <= config.moveSpeed ? (pauseSince ?? t) : nil
                if let p = pauseSince, t - p >= config.moveSeconds - 1e-9 { pause = max(pause, t - p) }
                if held(upSince, t, config.moveSeconds) {
                    if topY - bottomY >= minimumROM { beginConcentric(t, &events) } else {
                        phase = .ready
                    }
                }
            }

        case .concentric:
            slowSince = vy <= config.velocityThreshold ? (slowSince ?? t) : nil
            guard held(slowSince, t, config.endHoldSeconds) else { break }
            let end = refinedEnd(before: slowSince!)
            let rise = y - bottomY
            slowSince = nil
            if let need = requiredROM {
                if rise >= need - 1e-9 {
                    if rise >= minimumROM { lock(t, y: y, end: end, resumable: false, &events) } else { returnToReady(y) }
                } else if rise < Segmenter.stallMinimumRise {
                    // 预紧或底部微动，回到上一相位。
                    phase = order == .eccentricFirst ? .eccentric : .ready
                } else { phase = .stalled }
            } else if rise >= minimumROM {
                lock(t, y: y, end: end, resumable: true, &events)
            } else if rise < Segmenter.stallMinimumRise {
                phase = .ready
            } else { phase = .stalled }

        case .stalled:
            if vy > config.moveSpeed {
                phase = .concentric
                slowSince = nil
            } else if held(downSince, t, config.moveSeconds) {
                let attempted = order == .eccentricFirst ? topY - bottomY : y - bottomY
                if attempted >= minimumROM { events.append(.incomplete(currentCandidate)) }
                movementStart = downSince!
                pause = 0; pauseSince = nil
                phase = order == .eccentricFirst ? .eccentric : .ready
            }

        case .lowering:
            lockedY = max(lockedY, y)
            if canResume, lockedY - y < lockedROM / 2, held(upSince, t, config.moveSeconds) {
                canResume = false
                phase = .concentric
                slowSince = nil
                events.append(.resumed)
                break
            }
            if lockedY - y >= lockedROM / 2 { canResume = false }
            if y <= bottomY + config.returnFraction * lockedROM {
                phase = .ready
                baseX = x
                bottomY = y; topY = y
            }
        }
        return events
    }

    private mutating func beginConcentric(_ t: Double, _ events: inout [Event]) {
        phase = .concentric
        coarseStart = t
        slowSince = nil
        events.append(.concentricStarted)
    }

    private mutating func returnToReady(_ y: Double) {
        phase = .ready
        topY = y; bottomY = y
    }

    private mutating func lock(_ t: Double, y: Double, end: Double, resumable: Bool, _ events: inout [Event]) {
        events.append(.candidate(Candidate(movementStart: movementStart, coarseStart: coarseStart, coarseEnd: end, bottomPause: pause)))
        if order == .eccentricFirst {
            returnToReady(y)
        } else {
            phase = .lowering
            lockedY = y
            lockedROM = y - bottomY
            canResume = resumable
        }
    }

    /// 平滑速度有几十毫秒滞后。确认后用前后各两帧的直线斜率回定首次降到阈值的时刻。
    private func refinedEnd(before lagged: Double) -> Double {
        guard recent.count >= 6 else { return lagged }
        var slopes: [(t: Double, v: Double)] = []
        for i in 2..<(recent.count - 2) {
            let w = recent[(i - 2)...(i + 2)]
            let mt = w.reduce(0) { $0 + $1.t } / 5, my = w.reduce(0) { $0 + $1.y } / 5
            let sxx = w.reduce(0) { $0 + ($1.t - mt) * ($1.t - mt) }
            guard sxx > 0 else { continue }
            slopes.append((mt, w.reduce(0) { $0 + ($1.t - mt) * ($1.y - my) } / sxx))
        }
        let thr = config.velocityThreshold
        // 从平滑触发时刻向前找最近一次下穿。
        var best: Double?
        for i in 1..<max(slopes.count, 1) where slopes.count > 1 {
            let (p, q) = (slopes[i - 1], slopes[i])
            guard p.v > thr, q.v <= thr, q.t <= lagged + 1e-9 || best == nil else { continue }
            best = p.t + (q.t - p.t) * (thr - p.v) / (q.v - p.v)
        }
        guard let best, abs(best - lagged) <= 0.12 else { return lagged }
        return best
    }
}
