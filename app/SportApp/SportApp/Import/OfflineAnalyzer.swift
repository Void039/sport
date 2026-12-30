@preconcurrency import AVFoundation
import SportKernel

/// 离线分析的输入。画圈坐标与竖直方向都用显示画面表示，内部再换成编码画面。
struct OfflineRequest: Sendable {
    var info: VideoInfo
    var drawn: PlateOutline
    var startFrame: Int
    var plateDiameter: Double
    /// 画面竖直向上的方向，由用户用参考线确认。
    var up: Vector2
    var setup: SetConfiguration
}

struct OfflineResult: Sendable {
    var samples: [TrackSample]
    var snapshot: CalibrationSnapshot
    var reps: [RepResult]
    var boundaries: [Double]
    var backgroundMoved: Bool
}

enum OfflineError: LocalizedError {
    case tooSlow(TimingVerdict), calibration([PrecheckIssue])
    var errorDescription: String? {
        switch self {
        case .tooSlow(let v): v == .timeUnverified ? v.explanation : "自动测速需要 60 fps 以上的原片"
        case .calibration(let i): i.map(\.explanation).joined(separator: "\n")
        }
    }
}

/// 对导入视频逐帧跑同一套标定、追踪和结算。与实时录制共用内核，不播报。
enum OfflineAnalyzer {
    static func run(_ r: OfflineRequest, progress: @escaping @Sendable (Double) -> Void) async throws -> OfflineResult {
        guard r.info.timing.verdict != .timeUnverified, let tier = r.info.timing.tier else { throw OfflineError.tooSlow(r.info.timing.verdict) }
        let turn = r.info.turn, size = r.info.encodedSize
        let c = turn.toEncoded(Vector2(r.drawn.cx, r.drawn.cy), encoded: size), up = turn.directionToEncoded(r.up)
        let drawn = PlateOutline(cx: c.x, cy: c.y, radius: r.drawn.radius)

        let asset = AVURLAsset(url: r.info.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw VideoError.noTrack }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw VideoError.unreadable("无法解码") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: r.info.playerTime(frame: r.startFrame), end: .positiveInfinity)
        guard reader.startReading() else { throw VideoError.unreadable(reader.error?.localizedDescription ?? "未知原因") }

        // 标定窗里的画面也要追踪，先把定位结果攒起来，标定完成后从这些帧接着算。
        let locator = PlateLocator(), first = r.info.timeline.ticks[r.startFrame], total = max(r.info.frameCount - r.startFrame, 1)
        var calibrator = PlateCalibrator(), early: [(SampleTime, PlateFit)] = []
        var snapshot: CalibrationSnapshot?, tracker: PlateTracker?, background: BackgroundMonitor?, movedSince: Double?, moved = false
        var samples: [TrackSample] = [], index = 0, attempts = 0
        samples.reserveCapacity(total)

        while let b = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let pixels = CMSampleBufferGetImageBuffer(b) else { continue }
            let pts = CMTimeConvertScale(CMSampleBufferGetPresentationTimeStamp(b), timescale: r.info.timeline.timescale, method: .roundHalfAwayFromZero)
            let time = SampleTime(tick: pts.value - r.info.timeline.originTick, timescale: r.info.timeline.timescale)
            guard time.tick >= first else { continue }
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) else { continue }
            let image = GrayImage(base: UnsafePointer(base.assumingMemoryBound(to: UInt8.self)), width: CVPixelBufferGetWidthOfPlane(pixels, 0),
                                  height: CVPixelBufferGetHeightOfPlane(pixels, 0), rowBytes: CVPixelBufferGetBytesPerRowOfPlane(pixels, 0))
            index += 1
            if index % 30 == 0 { progress(Double(index) / Double(total)) }

            guard var t = tracker, let s = snapshot else {
                attempts += 1
                if let f = locator.calibrate(image, drawn: drawn) { calibrator.add(t: time.seconds, fit: f); early.append((time, f)) }
                // 60 fps 下静置 0.5 秒即可；高帧率素材按同样时长折算。
                let need = PlateCalibrator.recommendedFrames / 2 * max(tier.rawValue / 60, 1)
                guard early.count >= min(need, 60) else {
                    if attempts > 3 * need { throw OfflineError.calibration([.plateNotFound]) }
                    continue
                }
                switch calibrator.finish(plateDiameter: r.plateDiameter, up: up) {
                case .failure(let f): throw OfflineError.calibration(f.issues)
                case .success(let made):
                    snapshot = made
                    tracker = PlateTracker(snapshot: made)
                    let radius = made.outline?.radius ?? 100, m = BackgroundMonitor(image, avoidX: (made.origin.x - 3 * radius)...(made.origin.x + 3 * radius))
                    background = m.isUsable ? m : nil
                    samples = early.map { time, f in
                        let p = made.meters(Vector2(f.outline.cx, f.outline.cy))
                        return TrackSample(time: time, state: .measured, pixelX: f.outline.cx, pixelY: f.outline.cy, x: p.x, y: p.y, confidence: f.inlierFraction, calibration: 0)
                    }
                }
                continue
            }
            if !moved, let bg = background, index % 3 == 0 || movedSince != nil {
                let d = bg.displacement(image) ?? 0
                movedSince = d > bg.limit ? (movedSince ?? time.seconds) : nil
                if let m = movedSince, time.seconds - m >= 0.1 { moved = true }
            }
            if moved || t.hasScaleDrift {
                moved = true
                samples.append(TrackSample(time: time, state: .missing, calibration: 0, flags: .cameraMoved))
                continue
            }
            samples.append(t.process(image, time: time, isMoving: movedSince != nil))
            tracker = t
            _ = s
        }
        guard reader.status == .completed else { throw VideoError.unreadable(reader.error?.localizedDescription ?? "读取中断") }
        guard let snapshot else { throw OfflineError.calibration([.plateNotFound]) }

        var setup = r.setup
        setup.tier = tier
        setup.staticNoise = snapshot.staticNoise
        var engine = SetEngine(setup: setup)
        // 导入的整段视频由用户决定范围：换组提示一律按“继续”处理，只留下疑似边界供复核。
        for s in samples { for case .askEndSet in engine.ingest(s) { engine.continueSet() } }
        _ = engine.finish()
        progress(1)
        return OfflineResult(samples: samples, snapshot: snapshot, reps: engine.reps, boundaries: engine.suspectedBoundaries, backgroundMoved: moved)
    }
}
