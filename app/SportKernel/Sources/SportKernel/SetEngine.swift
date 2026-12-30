import Foundation

public struct SetConfiguration: Sendable, Codable, Equatable {
    public var order: MovementOrder
    public var minimumROM: Double
    /// 同一动作同一变式最近 20 次有效动作的行程中位数。
    public var historyROM: Double?
    public var announceMetric: VelocityMetric
    public var velocityLossMetric: VelocityMetric
    public var velocityLossThreshold: Double?
    /// 静置窗得到的位移噪声（m）。
    public var staticNoise: Double
    public var tier: FrameRateTier

    public init(order: MovementOrder, minimumROM: Double = 0.15, historyROM: Double? = nil,
                announceMetric: VelocityMetric = .mpv, velocityLossMetric: VelocityMetric = .mcv,
                velocityLossThreshold: Double? = nil, staticNoise: Double = 0, tier: FrameRateTier = .fps60) {
        self.order = order
        self.minimumROM = minimumROM
        self.historyROM = historyROM
        self.announceMetric = announceMetric
        self.velocityLossMetric = velocityLossMetric
        self.velocityLossThreshold = velocityLossThreshold
        self.staticNoise = staticNoise
        self.tier = tier
    }
}

public enum SetEvent: Sendable, Equatable {
    case ready
    case walked
    case repSettled(RepResult, velocityLoss: Double?, announcement: Announcement?)
    /// 结算前已播报的动作被撤回，随后会合并重报。
    case repRetracted(UUID)
    case repIncomplete(RepResult)
    case velocityLossReached(Double)
    case lockLost(at: Double)
    case reacquired(at: Double)
    /// 末次动作后 60 秒没有新动作。
    case askEndSet(at: Double)
    case autoStop(at: Double)
}

/// 一次录制对应一组。实时采集、离线重放和测试共用这一个引擎，结果逐位一致。
public struct SetEngine: Sendable {
    public let setup: SetConfiguration
    public let config: AlgorithmConfig
    public private(set) var reps: [RepResult] = []
    public private(set) var suspectedBoundaries: [Double] = []
    public private(set) var hudVelocity: Double?
    public private(set) var isReady = false

    private struct Pending: Sendable {
        var id: UUID
        var candidate: Segmenter.Candidate
        var lastIndex: Int
        var lostTail: Bool
        var merged: Bool
    }

    private let settler: SettlementEngine
    private let resampler: GridResampler
    private let gapRule: GapRule
    private var segmenter: Segmenter
    private var lock: LockMonitor?
    private var lossTracker: VelocityLossTracker
    private var fx = OneEuroFilter(), fy = OneEuroFilter()

    // 可信样本。segmentStart 为当前有效段在数组中的起点。
    private var times: [Double] = []
    private var ys: [Double] = []
    private var segmentStart = 0
    private var segmentIsRecalibrated = false
    private var calibration: Int?
    private var gaps: [Gap] = []
    private var pending: Pending?
    private var mergedStart: Segmenter.Candidate?
    private var nextIsMerged = false

    private var lastRepEnd: Double?
    private var askedAt: Double?
    private var keepGoing = false
    private var stopped = false

    public init(setup: SetConfiguration, config: AlgorithmConfig = .current) {
        self.setup = setup
        self.config = config
        settler = SettlementEngine(config: config)
        resampler = GridResampler(tier: setup.tier, gridHz: config.gridHz)
        gapRule = GapRule(period: 1 / Double(setup.tier.rawValue), limit: config.maximumInterpolatedGap)
        segmenter = Segmenter(order: setup.order, minimumROM: setup.minimumROM, historyROM: setup.historyROM, config: config)
        lossTracker = VelocityLossTracker(thresholdPercent: setup.velocityLossThreshold)
    }

    public var velocityLoss: VelocityLossTracker { lossTracker }
    private var isOlympic: Bool { setup.order == .olympic }

    // MARK: 输入

    /// 看门计时。没有新帧时也要定期调用，时间与样本同一时间轴。
    public mutating func tick(_ now: Double) -> [SetEvent] {
        var events: [SetEvent] = []
        if lock?.tick(now) == true { events += handleLockLoss(now) }
        events += checkBoundary(now)
        return events
    }

    /// 用户在换组提示里选择继续。
    public mutating func continueSet() {
        keepGoing = true
        askedAt = nil
    }

    public mutating func ingest(_ sample: TrackSample) -> [SetEvent] {
        let t = sample.time.seconds
        if lock == nil { lock = LockMonitor(start: t, config: config) }
        var events = tick(t)
        let qualified = sample.state.isTrusted && sample.x != nil && sample.y != nil
        switch lock!.observe(t, qualified: qualified) {
        case .lost, .candidate:
            hudVelocity = nil
            return events
        case .reacquired:
            events.append(.reacquired(at: t))
        case .trusted:
            break
        }
        events += accept(t: t, x: sample.x!, y: sample.y!, calibration: sample.calibration)
        return events
    }

    /// 停录。尾部不足的动作保留计次，速度留空。
    public mutating func finish() -> [SetEvent] {
        guard var p = pending else { return [] }
        p.lostTail = true
        pending = p
        return settlePending()
    }

    // MARK: 内部

    private mutating func handleLockLoss(_ t: Double) -> [SetEvent] {
        var events: [SetEvent] = [.lockLost(at: t)]
        if pending != nil {
            pending!.lostTail = true
            events += settlePending()
        }
        if segmenter.isInRep, !isOlympic {
            let c = segmenter.currentCandidate
            let rep = RepResult(source: .automatic, status: .needsReview, issues: [.lockLost], movementStart: c.movementStart,
                                coarseStart: c.coarseStart, coarseEnd: c.coarseEnd, bottomPause: c.bottomPause, algorithmVersion: config.version)
            reps.append(rep)
            events.append(.repSettled(rep, velocityLoss: nil, announcement: nil))
            markRep(end: c.coarseEnd)
        }
        segmenter.reset()
        isReady = false
        hudVelocity = nil
        return events
    }

    private mutating func accept(t: Double, x: Double, y: Double, calibration c: Int) -> [SetEvent] {
        var events: [SetEvent] = []
        var dt: Double?
        if let last = times.last {
            guard t > last else { return [] }
            dt = t - last
            let changed = c != calibration
            if changed || gapRule.isGap(t - last) {
                let long = changed || gapRule.isTooLong(t - last)
                gaps.append(Gap(start: last, end: t, tooLong: long))
                if long {
                    if pending != nil { pending!.lostTail = true; events += settlePending() }
                    segmentStart = times.count
                    segmentIsRecalibrated = changed
                }
                if changed {
                    // 新标定段的尺度和原点都变了，未闭合的相位作废。
                    segmenter.reset()
                    isReady = false
                    fx = OneEuroFilter(); fy = OneEuroFilter()
                    dt = nil
                }
            }
        }
        calibration = c
        times.append(t)
        ys.append(y)

        let sx = fx.filter(x, dt: dt), sy = fy.filter(y, dt: dt)
        hudVelocity = fy.rate
        if isOlympic { return events }

        for e in segmenter.process(t: t, x: sx, y: sy, rawY: y, vx: fx.rate, vy: fy.rate) {
            switch e {
            case .baseline:
                isReady = true
                events.append(.ready)
            case .walked:
                isReady = false
                events.append(.walked)
            case .concentricStarted:
                askedAt = nil
            case .candidate(var cand):
                if let first = mergedStart {
                    cand.movementStart = first.movementStart
                    cand.coarseStart = first.coarseStart
                }
                pending = Pending(id: UUID(), candidate: cand,
                                  lastIndex: GridResampler.lastIndex(coarseEnd: cand.coarseEnd, tail: config.tailFrames, hz: config.gridHz),
                                  lostTail: false, merged: mergedStart != nil)
                mergedStart = nil
            case .resumed:
                if let p = pending {
                    // 还没结算就继续上行，直接合并，不算撤回。
                    mergedStart = p.candidate
                    pending = nil
                } else if let last = reps.last {
                    mergedStart = Segmenter.Candidate(movementStart: last.movementStart ?? 0, coarseStart: last.coarseStart ?? 0,
                                                      coarseEnd: last.coarseEnd ?? 0, bottomPause: last.bottomPause ?? 0)
                    reps.removeLast()
                    segmenter.withdrawLast()
                    rebuildLoss()
                    events.append(.repRetracted(last.id))
                }
            case .incomplete(let cand):
                let rep = RepResult(source: .automatic, status: .incomplete, movementStart: cand.movementStart, coarseStart: cand.coarseStart,
                                    coarseEnd: cand.coarseEnd, bottomPause: cand.bottomPause, algorithmVersion: config.version)
                mergedStart = nil
                reps.append(rep)
                markRep(end: cand.coarseEnd)
                events.append(.repIncomplete(rep))
            }
        }
        if let p = pending, t >= resampler.requiredSampleTime(lastIndex: p.lastIndex) { events += settlePending() }
        return events
    }

    private mutating func settlePending() -> [SetEvent] {
        guard let p = pending else { return [] }
        pending = nil
        let c = p.candidate
        var rep = RepResult(id: p.id, source: .automatic, status: .needsReview, movementStart: c.movementStart,
                            coarseStart: c.coarseStart, coarseEnd: c.coarseEnd, bottomPause: c.bottomPause, algorithmVersion: config.version)
        if p.merged { rep.issues.append(.mergedAfterResume) }
        if p.lostTail {
            rep.issues.append(.missingTail)
        } else {
            let segment = SegmentView(times: times[segmentStart...], ys: ys[segmentStart...], gaps: gaps, recalibrated: segmentIsRecalibrated)
            RepSettler(settler: settler, resampler: resampler, staticNoise: setup.staticNoise)
                .settle(&rep, in: segment, lastIndex: p.lastIndex, manual: nil)
        }
        if let rom = rep.settlement?.rom, rep.status == .valid { segmenter.confirm(rom: rom) }
        reps.append(rep)
        markRep(end: c.coarseEnd)

        let (loss, reached) = lossTracker.add(rep.velocity(setup.velocityLossMetric))
        let speech = rep.hasUsableVelocity
            ? Announcement(preferred: setup.announceMetric, mcv: rep.velocity(.mcv), mpv: rep.velocity(.mpv)) : nil
        var events: [SetEvent] = [.repSettled(rep, velocityLoss: loss, announcement: speech)]
        if reached, let loss { events.append(.velocityLossReached(loss)) }
        return events
    }

    private mutating func rebuildLoss() {
        // 撤回后按剩余动作重建，但已经提示过的截停不再重复。
        var fresh = VelocityLossTracker(thresholdPercent: setup.velocityLossThreshold, alreadyTriggered: lossTracker.hasTriggered)
        for r in reps { _ = fresh.add(r.velocity(setup.velocityLossMetric)) }
        lossTracker = fresh
    }

    private mutating func markRep(end: Double) {
        if let last = lastRepEnd, end - last >= config.boundaryPromptSeconds { suspectedBoundaries.append(last) }
        lastRepEnd = end
        askedAt = nil
        keepGoing = false
    }

    private mutating func checkBoundary(_ now: Double) -> [SetEvent] {
        guard !stopped, !keepGoing, let last = lastRepEnd, !segmenter.isInRep, pending == nil else { return [] }
        if let asked = askedAt {
            guard now - asked >= config.boundaryStopSeconds - Tolerance.time else { return [] }
            stopped = true
            return [.autoStop(at: now)]
        }
        guard now - last >= config.boundaryPromptSeconds - Tolerance.time else { return [] }
        askedAt = now
        return [.askEndSet(at: now)]
    }
}

/// 一段连续可信样本。
struct SegmentView {
    var times: ArraySlice<Double>
    var ys: ArraySlice<Double>
    var gaps: [Gap]
    var recalibrated: Bool
}

struct RepSettler {
    let settler: SettlementEngine
    let resampler: GridResampler
    let staticNoise: Double

    func settle(_ rep: inout RepResult, in segment: SegmentView, lastIndex: Int, manual: ManualBounds?) {
        let config = settler.config
        rep.settlement = nil
        rep.status = .needsReview
        func fail(_ issue: RepIssue) { if !rep.issues.contains(issue) { rep.issues.append(issue) } }
        guard let start = rep.coarseStart, let end = rep.coarseEnd, let first = segment.times.first else { return fail(.invalidInterval) }
        // 本段在动作开始之后才开始，说明动作中途断过。
        if first > (rep.movementStart ?? start) { return fail(.trackingGap) }
        guard let window = resampler.window(times: segment.times, values: segment.ys, lastIndex: lastIndex) else { return fail(.missingTail) }
        let s: Settlement
        do {
            s = try settler.settle(window, startHint: start, endHint: end, staticNoise: staticNoise, manual: manual)
        } catch {
            switch error {
            case .notEnoughSamples: fail(.notEnoughSamples)
            case .noStartCrossing: fail(.noStartCrossing)
            case .noEndCrossing: fail(.noEndCrossing)
            case .nonPositiveDuration, .nonPositiveVelocity: fail(.invalidInterval)
            }
            return
        }
        guard s.start - first >= config.minimumLeadSeconds - 1e-9 else { return fail(.shortLead) }
        if segment.recalibrated, s.start - first < config.segmentWarmupSeconds - 1e-9 { return fail(.segmentWarmup) }
        for g in segment.gaps where g.overlaps(s.start, s.end) || g.covers(s.start) || g.covers(s.end) {
            if g.tooLong { return fail(.trackingGap) }
            let keys = [s.start, s.end, s.firstPeakTime, s.peakTime] + (s.propulsionEnd.map { [$0] } ?? [])
            if keys.contains(where: g.covers) { return fail(.gapAtKeyPhase) }
        }
        rep.settlement = s
        rep.status = .valid
        if s.band == nil { fail(.positionNoise) } else if s.branch == .uncertain { fail(.uncertainPropulsion) }
        if s.branch == .lowSpeed { fail(.lowSpeedAsMCV) }
    }
}
