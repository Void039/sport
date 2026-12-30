@preconcurrency import AVFoundation
import SportAprilTag
import SportKernel

enum TrackingTarget: Equatable, Sendable {
    /// 实测片径（米）。
    case plate(diameter: Double)
    /// 期望 ID 与检测角点间实测边长（米）。只作工程对照。
    case tag(id: Int, edge: Double)
}

enum PipelinePhase: Equatable, Sendable {
    /// 等用户画圈。
    case aiming
    case calibrating(progress: Double)
    /// 已锁定，可以开始。
    case tracking
    /// 手机或画面方向动过，需要重新标定。
    case needsCalibration
}

/// 交给界面的一帧状态。界面可以跳过任意几帧。
struct PipelineFrame: Sendable {
    var phase = PipelinePhase.aiming
    var isRecording = false
    var isReady = false
    var imageSize = Vector2(1080, 1920)
    var outline: PlateOutline?
    var center: Vector2?
    var isTrusted = false
    var path: [Vector2] = []
    var velocity: Double?
    var elapsed = 0.0
    var issues: [PrecheckIssue] = []
    var measuredFrameRate: Double?
}

enum PipelineEvent: Sendable {
    case calibrated(CalibrationSnapshot)
    case calibrationFailed([PrecheckIssue])
    case cameraMoved
    /// 画面方向变了，需要重新画圈。
    case rotated
    case set(SetEvent)
    case finished(recordingID: UUID, failure: String?)
}

struct RecordingRequest: Sendable {
    var recordingID = UUID()
    var set: SetDraft
    var setup: SetConfiguration
    var isVideoOnly: Bool
    var isPrecheckOverridden: Bool
}

/// 杠铃录制的实时链路。除标明的入口外，全部状态只在相机的采集队列上读写。
///
/// 画面 → 片面外圆 → 米制样本 → 组引擎 → 播报与落盘；视频写入与界面刷新各自限流，互不等待。
final class RecordingPipeline: @unchecked Sendable {
    private let camera: CameraController
    private let motion: MotionMonitor
    private let announcer: Announcer
    private let journal: RecordingJournal
    private var queue: DispatchQueue { camera.captureQueue }

    /// 主线程回调。
    var onFrame: (@MainActor @Sendable (PipelineFrame) -> Void)?
    var onEvent: (@MainActor @Sendable (PipelineEvent) -> Void)?

    private enum Tracker {
        case plate(PlateTracker)
        case tag(TagTracker)
    }

    // 标定
    private var target = TrackingTarget.plate(diameter: 0.45)
    private var drawn: PlateOutline?
    private var orientation = ViewOrientation.portrait
    private var phase = PipelinePhase.aiming
    private var calibrator = PlateCalibrator()
    private var tagFrames: [[Vector2]] = []
    private var tagDetector: TagDetector?
    private var calibrationStarted: Double?
    private var snapshot: CalibrationSnapshot?
    private var baseline: CameraAttitude?
    private var background: BackgroundMonitor?
    private var needsBackground = false
    private var movedSince: Double?
    private var tracker: Tracker?
    private let vision = VisionHint()
    private var hint: Vector2?
    private let locator = PlateLocator()

    // 时间
    private var origin: CMTime?
    private var lastTime = 0.0
    private var lastArrival: UInt64 = 0
    private var recentTimes: [Double] = []
    private var frameIndex = 0

    // 录制
    private struct Active {
        var request: RecordingRequest
        var engine: SetEngine
        var writer: VideoWriter
        var fileName: String
        var buffer: [TrackSample] = []
        var sequence = 0
        var calibrationIndex = 0
        var spoken: [UUID: Announcement] = [:]
        var drafts: [FeedbackDraft] = []
        var stopAt: Double?
        var failure: String?
        var diagnostics = CaptureDiagnostics()
        var latencies: [Double] = []
        var costs: [Double] = []
    }
    private var pendingStart: RecordingRequest?
    private var active: Active?
    private var watchdog: DispatchSourceTimer?

    // 界面
    private var path: [(t: Double, p: Vector2)] = []
    private var lastPublished = -1.0
    private var publishInterval = 1.0 / 60
    private var latest = PipelineFrame()

    init(camera: CameraController, motion: MotionMonitor, announcer: Announcer, journal: RecordingJournal) {
        self.camera = camera
        self.motion = motion
        self.announcer = announcer
        self.journal = journal
        camera.onFrame = { [weak self] in self?.handle($0) }
        camera.onDrop = { [weak self] in self?.handleDrop($0) }
        camera.onInterruption = { [weak self] reason in
            guard let self else { return }
            self.queue.async { self.finalize(failure: reason) }
        }
    }

    // MARK: 入口（任意线程）

    func setOrientation(_ o: ViewOrientation) {
        queue.async {
            guard o != self.orientation else { return }
            self.orientation = o
            self.recentTimes.removeAll()
            // 画面宽高会对调，原来画的圈和标定都不能再用。
            self.drawn = nil
            if self.snapshot != nil { self.invalidateCalibration() } else { self.phase = .aiming }
            self.send(.rotated)
        }
    }

    /// 更新画圈位置，还不开始标定。
    func draw(_ outline: PlateOutline?) { queue.async { self.drawn = outline } }

    func calibrate(_ target: TrackingTarget) {
        camera.lockOptics()
        queue.async {
            self.target = target
            self.calibrator.reset()
            self.tagFrames.removeAll()
            self.calibrationStarted = nil
            self.phase = .calibrating(progress: 0)
            if case .tag = target, self.tagDetector == nil { self.tagDetector = TagDetector() }
        }
    }

    func start(_ request: RecordingRequest) {
        queue.async { if self.active == nil { self.pendingStart = request } }
    }

    /// 正常停止会再等一小段尾部画面，让最后一次动作能结算。
    func stop(failure: String? = nil) {
        queue.async {
            guard self.active != nil else { return }
            if let failure { self.finalize(failure: failure) } else if self.active?.stopAt == nil { self.active?.stopAt = self.lastTime + 0.15 }
        }
    }

    func continueSet() { queue.async { self.active?.engine.continueSet() } }
    func setLowPower(_ on: Bool) { queue.async { self.publishInterval = on ? 1.0 / 30 : 1.0 / 60 } }

    func tearDown() {
        queue.async {
            self.finalize(failure: self.active == nil ? nil : "离开了录制页")
            self.watchdog?.cancel()
            self.watchdog = nil
        }
    }

    // MARK: 每帧

    private func handle(_ sampleBuffer: CMSampleBuffer) {
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let arrival = DispatchTime.now().uptimeNanoseconds
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isNumeric else { return }
        if let r = pendingStart {
            pendingStart = nil
            begin(r, first: pts, width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
        }
        if origin == nil { origin = pts }
        let time = sampleTime(pts), t = time.seconds
        lastTime = t
        lastArrival = arrival
        frameIndex += 1
        noteFrameRate(t)
        startWatchdog()

        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) else { return }
        let image = GrayImage(base: UnsafePointer(base.assumingMemoryBound(to: UInt8.self)), width: CVPixelBufferGetWidthOfPlane(pixels, 0),
                              height: CVPixelBufferGetHeightOfPlane(pixels, 0), rowBytes: CVPixelBufferGetBytesPerRowOfPlane(pixels, 0))
        latest.imageSize = Vector2(Double(image.width), Double(image.height))

        active?.writer.append(sampleBuffer)
        if let e = active?.writer.error { return finalize(failure: "视频写入失败：\(e)") }

        switch phase {
        case .aiming: aim(image)
        case .calibrating: calibrateStep(image, t: t)
        case .tracking: track(image, pixels: pixels, time: time)
        case .needsCalibration: ingest(TrackSample(time: time, state: .missing, calibration: active?.calibrationIndex ?? 0, flags: .cameraMoved))
        }
        noteCosts(pts: pts, arrival: arrival)
        if active == nil, frameIndex % 6 == 0 { camera.tuneExposure() }
        if let s = active?.stopAt, t >= s { finalize(failure: nil) }
        publish(t)
    }

    private func handleDrop(_ sampleBuffer: CMSampleBuffer) {
        guard active != nil, origin != nil else { return }
        active?.diagnostics.droppedByCamera += 1
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isNumeric else { return }
        let time = sampleTime(pts)
        guard time.seconds > lastTime else { return }
        lastTime = time.seconds
        ingest(TrackSample(time: time, state: .missing, calibration: active?.calibrationIndex ?? 0, flags: .droppedFrame))
    }

    private func sampleTime(_ pts: CMTime) -> SampleTime {
        let scale: CMTimeScale = 1_000_000_000
        let a = CMTimeConvertScale(pts, timescale: scale, method: .roundHalfAwayFromZero), b = CMTimeConvertScale(origin ?? pts, timescale: scale, method: .roundHalfAwayFromZero)
        return SampleTime(tick: a.value - b.value, timescale: scale)
    }

    private func noteFrameRate(_ t: Double) {
        if let l = recentTimes.last, t <= l { recentTimes.removeAll() }
        recentTimes.append(t)
        if recentTimes.count > 61 { recentTimes.removeFirst() }
        guard recentTimes.count >= 31, let a = recentTimes.first, let b = recentTimes.last else { latest.measuredFrameRate = nil; return }
        latest.measuredFrameRate = Double(recentTimes.count - 1) / (b - a)
    }

    // MARK: 预检与标定

    private func precheck(center: Vector2?) -> [PrecheckIssue] {
        let s = camera.status, size = latest.imageSize
        return Precheck.evaluate(PrecheckInput(
            attitude: motion.attitude(orientation), center: center, width: size.x, height: size.y, exposureSeconds: s.exposure,
            maximumExposure: camera.purpose.maximumExposure, isUnderexposed: s.isUnderexposed, measuredFrameRate: latest.measuredFrameRate,
            requiredFrameRate: Double(max(s.frameRate, 60)), freeBytes: MediaLibrary.freeBytes,
            requiredBytes: VideoWriter.bytesNeeded(width: max(s.width, 1280), height: max(s.height, 720), frameRate: max(s.frameRate, 60), seconds: 180) + 200_000_000,
            isThermallyLimited: ProcessInfo.processInfo.thermalState == .critical))
    }

    private func aim(_ image: GrayImage) {
        guard let d = drawn else { latest.outline = nil; latest.center = nil; return }
        // 画圈时每 4 帧试拟合一次，让用户看到是否吸附到外缘。
        if frameIndex % 4 == 0 {
            let f = locator.calibrate(image, drawn: d)
            latest.outline = f?.outline
            latest.isTrusted = f != nil
        }
        if frameIndex % 30 == 0 { latest.issues = precheck(center: Vector2(d.cx, d.cy)) }
    }

    private func calibrateStep(_ image: GrayImage, t: Double) {
        let started = calibrationStarted ?? t
        calibrationStarted = started
        var count = 0
        switch target {
        case .plate:
            guard let d = drawn else { phase = .aiming; return }
            if let f = locator.calibrate(image, drawn: d) {
                calibrator.add(t: t, fit: f)
                latest.outline = f.outline
                latest.isTrusted = true
            } else { latest.isTrusted = false }
            count = calibrator.count
        case .tag(let id, _):
            if let hit = tagDetector?.detect(image).first(where: { $0.id == id && $0.decisionMargin >= 20 }) {
                tagFrames.append(hit.corners)
                latest.center = TagCalibration.center(hit.corners)
                latest.isTrusted = true
            } else { latest.isTrusted = false }
            count = tagFrames.count
        }
        phase = .calibrating(progress: min(Double(count) / Double(PlateCalibrator.recommendedFrames), 1))
        // 正常收满 60 帧；两秒后只要够 15 帧也可以完成。
        let waited = t - started
        if count >= PlateCalibrator.recommendedFrames || (waited > 2 && count >= PlateCalibrator.minimumFrames) {
            finishCalibration(image, t: t)
        } else if waited > 3 {
            failCalibration([target.isPlate ? .plateNotFound : .tagTooSmall])
        }
    }

    private func finishCalibration(_ image: GrayImage, t: Double) {
        let attitude = motion.attitude(orientation) ?? .level
        let overridden = active?.request.isPrecheckOverridden ?? false
        let result: Result<CalibrationSnapshot, CalibrationFailure>
        switch target {
        case .plate(let d): result = calibrator.finish(plateDiameter: d, up: attitude.up, isPrecheckOverridden: overridden)
        case .tag(_, let edge): result = TagCalibration.make(frames: tagFrames, edge: edge, up: attitude.up, knownDistances: [])
        }
        switch result {
        case .failure(let f): failCalibration(f.issues)
        case .success(let s):
            snapshot = s
            baseline = motion.attitude(orientation)
            movedSince = nil
            hint = nil
            path.removeAll()
            let index = active.map { $0.calibrationIndex + 1 } ?? 0
            active?.calibrationIndex = index
            switch target {
            case .plate: tracker = PlateTracker(snapshot: s, calibrationIndex: index).map { .plate($0) }
            case .tag(let id, _): tracker = tagDetector.map { .tag(TagTracker(snapshot: s, expectedID: id, detector: $0, calibrationIndex: index)) }
            }
            setBackground(image, around: s.origin.x, radius: s.outline?.radius ?? s.physicalSize / s.metersPerPixel)
            phase = .tracking
            latest.issues = precheck(center: s.origin)
            if active != nil { saveCalibration(s, index: index, start: t) }
            send(.calibrated(s))
        }
    }

    private func failCalibration(_ issues: [PrecheckIssue]) {
        phase = active == nil ? .aiming : .needsCalibration
        send(.calibrationFailed(issues))
    }

    private func setBackground(_ image: GrayImage, around x: Double, radius: Double) {
        let m = BackgroundMonitor(image, avoidX: (x - 3 * radius)...(x + 3 * radius))
        background = m.isUsable ? m : nil
    }

    private func saveCalibration(_ s: CalibrationSnapshot, index: Int, start: Double) {
        guard let id = active?.request.recordingID else { return }
        let c = camera.status, issues = latest.issues
        journal.submit { await $0.addCalibration(recordingID: id, index: index, start: start, snapshot: s, exposure: c.exposure, iso: c.iso, format: c.note, issues: issues) }
    }

    private func invalidateCalibration() {
        snapshot = nil
        tracker = nil
        background = nil
        movedSince = nil
        phase = active == nil ? .aiming : .needsCalibration
        send(.cameraMoved)
    }

    // MARK: 追踪

    /// 姿态变化超过 2°、背景位移超过短边 1% 或片面尺度漂移，持续 100 毫秒判为手机被碰动。
    private func cameraMoved(_ image: GrayImage, t: Double) -> Bool {
        var moved = false
        if let b = baseline, let now = motion.attitude(orientation), now.angle(to: b) > 2 { moved = true }
        if !moved, let bg = background, frameIndex % 3 == 0 || movedSince != nil, let d = bg.displacement(image), d > bg.limit { moved = true }
        movedSince = moved ? (movedSince ?? t) : nil
        if case .plate(let p)? = tracker, p.hasScaleDrift { return true }
        return movedSince.map { t - $0 >= 0.1 - 1e-9 } ?? false
    }

    private func track(_ image: GrayImage, pixels: CVPixelBuffer, time: SampleTime) {
        if cameraMoved(image, t: time.seconds) {
            invalidateCalibration()
            return ingest(TrackSample(time: time, state: .missing, calibration: active?.calibrationIndex ?? 0, flags: .cameraMoved))
        }
        let sample: TrackSample
        switch tracker {
        case .plate(var p)?:
            sample = p.process(image, time: time, hint: hint, isMoving: movedSince != nil)
            hint = nil
            if sample.state.isTrusted { vision.remember(pixels, outline: p.currentOutline) } else { hint = vision.search(pixels) }
            latest.outline = p.currentOutline
            tracker = .plate(p)
        case .tag(var g)?:
            sample = g.process(image, time: time)
            tracker = .tag(g)
        case nil: return
        }
        latest.isTrusted = sample.state.isTrusted
        latest.center = sample.pixelX.flatMap { x in sample.pixelY.map { Vector2(x, $0) } }
        if sample.state.isTrusted, let c = latest.center { path.append((time.seconds, c)) }
        path.removeAll { $0.t < time.seconds - 2.5 }
        ingest(sample)
    }

    // MARK: 录制

    private func begin(_ r: RecordingRequest, first: CMTime, width: Int, height: Int) {
        guard r.isVideoOnly || snapshot != nil else { return send(.finished(recordingID: r.recordingID, failure: "还没有完成标定")) }
        let name = MediaLibrary.newFileName(), c = camera.status
        do {
            let writer = try VideoWriter(url: MediaLibrary.url(name), width: width, height: height, frameRate: c.frameRate)
            var setup = r.setup
            setup.staticNoise = snapshot?.staticNoise ?? 0
            setup.tier = FrameRateTier(rawValue: c.frameRate) ?? .fps60
            origin = first
            recentTimes.removeAll()
            path.removeAll()
            movedSince = nil
            lastPublished = -1
            switch tracker {
            case .plate(let p)?: tracker = .plate(p.restarted())
            case .tag(let g)?: tracker = .tag(g.restarted())
            case nil: break
            }
            active = Active(request: r, engine: SetEngine(setup: setup), writer: writer, fileName: name)
            active?.diagnostics.staticNoiseMm = snapshot.map { $0.staticNoise * 1000 }
            let kind: TrackerKind = r.isVideoOnly ? .none : target.isPlate ? .visionTap : .aprilTag
            let asset = AssetDraft(isImported: false, kind: "barbell", width: Double(width), height: Double(height))
            let engineering = snapshot?.isEngineeringOnly ?? false, fixed = setup
            journal.submit { await $0.begin(recordingID: r.recordingID, set: r.set, tracker: kind, tier: fixed.tier, setup: fixed, isVideoOnly: r.isVideoOnly,
                                            isEngineeringOnly: engineering, asset: asset, fileName: name) }
            if var s = snapshot, !r.isVideoOnly {
                s.isPrecheckOverridden = r.isPrecheckOverridden
                saveCalibration(s, index: 0, start: 0)
            }
        } catch { send(.finished(recordingID: r.recordingID, failure: error.localizedDescription)) }
    }

    private func ingest(_ sample: TrackSample) {
        guard active != nil, !active!.request.isVideoOnly else { return }
        active!.buffer.append(sample)
        let events = active!.engine.ingest(sample)
        latest.velocity = active!.engine.hudVelocity
        latest.isReady = active!.engine.isReady
        dispatch(events)
        if active != nil, active!.buffer.count >= 600 { flush() }
    }

    /// 处理引擎事件：先播报，再落盘，最后通知界面。
    private func dispatch(_ events: [SetEvent]) {
        guard !events.isEmpty, active != nil else { return }
        var tokens: [VoiceToken] = [], urgent = false, needsCheckpoint = false, shouldStop = false
        let speak = UserDefaults.standard.bool(forKey: PreferenceKey.announceSpeed)
        for e in events {
            switch e {
            case .ready, .walked: break
            case .repSettled(let rep, let loss, let announcement):
                needsCheckpoint = true
                active!.drafts.append(FeedbackDraft(kind: .velocity, at: lastTime, repID: rep.id, announcement: announcement, velocityLoss: loss))
                if let announcement {
                    active!.spoken[rep.id] = announcement
                    if speak { tokens += announcement.tokens }
                }
            case .repIncomplete: needsCheckpoint = true
            case .repRetracted(let id):
                needsCheckpoint = true
                active!.drafts.append(FeedbackDraft(kind: .velocity, at: lastTime, repID: id, isRetraction: true))
            case .velocityLossReached(let loss):
                tokens.append(.stopSet)
                active!.drafts.append(FeedbackDraft(kind: .velocityLossReached, at: lastTime, velocityLoss: loss))
            case .lockLost(let at):
                tokens = [.lockLost]
                urgent = true
                needsCheckpoint = true
                active!.drafts.append(FeedbackDraft(kind: .lockLost, at: at))
            case .reacquired(let at): active!.drafts.append(FeedbackDraft(kind: .reacquired, at: at))
            case .askEndSet(let at):
                tokens.append(.askEndSet)
                active!.drafts.append(FeedbackDraft(kind: .askEndSet, at: at))
            case .autoStop(let at):
                tokens.append(.recordingStopped)
                shouldStop = true
                active!.drafts.append(FeedbackDraft(kind: .autoStop, at: at))
            }
        }
        if !tokens.isEmpty { announcer.play(tokens, isUrgent: urgent) }
        if needsCheckpoint { flush(); checkpoint() }
        for e in events { send(.set(e)) }
        if shouldStop { finalize(failure: nil) }
    }

    private func flush() {
        guard let a = active, !a.buffer.isEmpty else { return }
        let id = a.request.recordingID, n = a.sequence, samples = a.buffer
        journal.submit { await $0.append(recordingID: id, sequence: n, samples: samples) }
        active?.sequence += 1
        active?.buffer.removeAll(keepingCapacity: true)
    }

    private func checkpoint() {
        guard let a = active else { return }
        let id = a.request.recordingID, reps = a.engine.reps, spoken = a.spoken, drafts = a.drafts
        journal.submit { await $0.checkpoint(recordingID: id, reps: reps, spoken: spoken, events: drafts) }
        active?.drafts.removeAll()
    }

    private func finalize(failure: String?) {
        guard active != nil else { return }
        // 停录时最后一次动作可能还没结算。
        let tail = active!.request.isVideoOnly ? [] : active!.engine.finish()
        for case .repSettled(let rep, let loss, _) in tail { active!.drafts.append(FeedbackDraft(kind: .velocity, at: lastTime, repID: rep.id, velocityLoss: loss, failure: "停录时结算，未播报")) }
        flush()
        checkpoint()
        guard var a = active else { return }
        active = nil
        a.diagnostics.skippedByWriter = a.writer.skippedFrames
        a.diagnostics.trackLatencyP50 = a.latencies.percentile(0.5)
        a.diagnostics.trackLatencyP95 = a.latencies.percentile(0.95)
        a.diagnostics.processP95 = a.costs.percentile(0.95)
        let id = a.request.recordingID, duration = lastTime, boundaries = a.engine.suspectedBoundaries, writer = a.writer, diagnostics = a.diagnostics
        Task {
            var file: FinishedFile?, note = failure
            do { file = try await writer.finish() } catch { note = [failure, error.localizedDescription].compactMap { $0 }.joined(separator: "；") }
            let result = file, message = note
            journal.submit { [weak self] w in
                await w.finish(recordingID: id, duration: duration, boundaries: boundaries, diagnostics: diagnostics, file: result, failure: message)
                self?.send(.finished(recordingID: id, failure: message))
            }
        }
    }

    // MARK: 看门计时与埋点

    /// 没有新画面时也要能发现失锁。时间等于最后一帧时间加上之后经过的单调时间。
    private func startWatchdog() {
        guard watchdog == nil else { return }
        let w = DispatchSource.makeTimerSource(queue: queue)
        w.schedule(deadline: .now() + 0.05, repeating: 0.05, leeway: .milliseconds(5))
        w.setEventHandler { [weak self] in
            guard let self, self.active != nil else { return }
            let now = self.lastTime + Double(DispatchTime.now().uptimeNanoseconds - self.lastArrival) / 1e9
            if let s = self.active?.stopAt, now > s + 0.3 { return self.finalize(failure: nil) }
            if self.active?.request.isVideoOnly == false, let events = self.active?.engine.tick(now) { self.dispatch(events) }
        }
        w.resume()
        watchdog = w
    }

    private func noteCosts(pts: CMTime, arrival: UInt64) {
        guard active != nil else { return }
        active!.diagnostics.frames += 1
        let now = DispatchTime.now().uptimeNanoseconds
        active!.costs.append(Double(now - arrival) / 1e6)
        if let clock = camera.session.synchronizationClock {
            let lag = CMTimeGetSeconds(CMTimeSubtract(CMClockGetTime(clock), pts)) * 1000
            if lag.isFinite, lag >= 0 { active!.latencies.append(lag) }
        }
    }

    private func publish(_ t: Double) {
        guard t - lastPublished >= publishInterval * 0.9 else { return }
        lastPublished = t
        latest.phase = phase
        latest.isRecording = active != nil
        latest.elapsed = active == nil ? 0 : t
        latest.path = path.map(\.p)
        let frame = latest, callback = onFrame
        DispatchQueue.main.async { MainActor.assumeIsolated { callback?(frame) } }
    }

    private func send(_ e: PipelineEvent) {
        let callback = onEvent
        DispatchQueue.main.async { MainActor.assumeIsolated { callback?(e) } }
    }
}

extension TrackingTarget {
    var isPlate: Bool { if case .plate = self { true } else { false } }
}

extension Array where Element == Double {
    /// 最近秩百分位数。
    func percentile(_ p: Double) -> Double? {
        guard !isEmpty else { return nil }
        let rank = Int((p * Double(count)).rounded(.up))
        return sorted()[Swift.min(Swift.max(rank, 1), count) - 1]
    }
}
