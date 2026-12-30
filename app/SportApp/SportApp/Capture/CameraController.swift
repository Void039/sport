@preconcurrency import AVFoundation
import SportKernel
import UIKit

enum CapturePurpose: Equatable, Sendable {
    case barbell(fps: Int, isOlympic: Bool)
    case jump
    var frameRate: Int { if case .barbell(let f, _) = self { f } else { 240 } }
    /// 常规杠铃动作不超过 4 毫秒，奥举和跳跃不超过 2 毫秒。
    var maximumExposure: Double { if case .barbell(_, false) = self { 0.004 } else { 0.002 } }
}

enum CameraError: LocalizedError {
    case unavailableOnMac, denied, noCamera, noFormat(Int), configuration
    var errorDescription: String? {
        switch self {
        case .unavailableOnMac: "Mac 上不支持录制，请在 iPhone 或 iPad 上录制"
        case .denied: "没有相机权限。可在系统设置里打开；不录制也能正常记录训练"
        case .noCamera: "找不到后置主摄"
        case .noFormat(let f): "这台设备的主摄不支持 \(f) fps 录制"
        case .configuration: "相机无法启动，请关闭其他使用相机的应用后重试"
        }
    }
}

struct CameraStatus: Equatable, Sendable {
    var width = 0
    var height = 0
    var frameRate = 0
    var exposure = 0.0
    var iso = 0.0
    var isUnderexposed = false
    var isInterrupted = false
    var note = ""
}

/// 后置 1× 主摄，只挂视频输出，不挂麦克风。
/// 会话配置只在 sessionQueue 进行，画面在 captureQueue 交付。
final class CameraController: NSObject, @unchecked Sendable {
    let session = AVCaptureSession()
    let captureQueue = DispatchQueue(label: "sport.capture", qos: .userInteractive)
    private let sessionQueue = DispatchQueue(label: "sport.session", qos: .userInitiated)
    private let output = AVCaptureVideoDataOutput()
    private(set) var device: AVCaptureDevice?
    private(set) var purpose = CapturePurpose.barbell(fps: 60, isOlympic: false)
    private var observers: [NSObjectProtocol] = []
    private var isConfigured = false

    /// 均在 captureQueue 调用。
    var onFrame: ((CMSampleBuffer) -> Void)?
    var onDrop: ((CMSampleBuffer) -> Void)?
    /// 会话被系统打断或出错。在任意队列调用。
    var onInterruption: ((String) -> Void)?

    static func authorize() async throws {
        guard Platform.canCapture else { throw CameraError.unavailableOnMac }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return
        case .notDetermined: if await AVCaptureDevice.requestAccess(for: .video) { return }
        default: break
        }
        throw CameraError.denied
    }

    // MARK: 配置

    func start(_ purpose: CapturePurpose) async throws {
        try await CameraController.authorize()
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            sessionQueue.async {
                do {
                    try self.configure(purpose)
                    self.session.startRunning()
                    guard self.session.isRunning else { throw CameraError.configuration }
                    c.resume()
                } catch { c.resume(throwing: error) }
            }
        }
    }

    func stop() {
        sessionQueue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    private func configure(_ purpose: CapturePurpose) throws {
        self.purpose = purpose
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { throw CameraError.noCamera }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if !isConfigured {
            session.sessionPreset = .inputPriority
            session.automaticallyConfiguresCaptureDeviceForWideColor = false
            let input = try AVCaptureDeviceInput(device: camera)
            guard session.canAddInput(input), session.canAddOutput(output) else { throw CameraError.configuration }
            session.addInput(input)
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            // 宁可丢帧也不积压，丢掉的帧要单独记录。
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: captureQueue)
            session.addOutput(output)
            observe()
            device = camera
            isConfigured = true
        }
        let format = try CameraController.format(for: camera, frameRate: purpose.frameRate)
        try camera.lockForConfiguration()
        defer { camera.unlockForConfiguration() }
        camera.activeFormat = format
        let period = CMTime(value: 1, timescale: CMTimeScale(purpose.frameRate))
        camera.activeVideoMinFrameDuration = period
        camera.activeVideoMaxFrameDuration = period
        camera.videoZoomFactor = 1
        if camera.isGeometricDistortionCorrectionSupported { camera.isGeometricDistortionCorrectionEnabled = true }
        if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
        if camera.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { camera.whiteBalanceMode = .continuousAutoWhiteBalance }
        if let c = output.connection(with: .video), c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = .off }
        applyShortShutter(camera, iso: nil)
    }

    /// 1080p 优先，其次 720p。同尺寸里取最高帧率最接近目标的格式，减少不必要的像素合并。
    static func format(for camera: AVCaptureDevice, frameRate: Int) throws -> AVCaptureDevice.Format {
        func maximum(_ f: AVCaptureDevice.Format) -> Double { f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0 }
        let usable = camera.formats.filter {
            CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange && maximum($0) >= Double(frameRate) - 0.5
        }
        for (w, h) in [(1920, 1080), (1280, 720)] as [(Int32, Int32)] {
            let same = usable.filter {
                let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
                return d.width == w && d.height == h
            }
            if let f = same.min(by: { ($0.isVideoBinned ? 1 : 0, maximum($0)) < ($1.isVideoBinned ? 1 : 0, maximum($1)) }) { return f }
        }
        throw CameraError.noFormat(frameRate)
    }

    // MARK: 曝光与对焦

    private func applyShortShutter(_ camera: AVCaptureDevice, iso requested: Float?) {
        guard camera.isExposureModeSupported(.custom) else { return }
        let f = camera.activeFormat
        let target = CMTime(seconds: purpose.maximumExposure, preferredTimescale: 1_000_000)
        let shutter = CMTimeClampToRange(target, range: CMTimeRange(start: f.minExposureDuration, end: f.maxExposureDuration))
        let current = Double(camera.iso) * CMTimeGetSeconds(camera.exposureDuration) / CMTimeGetSeconds(shutter)
        let iso = min(max(requested ?? Float(current.isFinite ? current : 400), f.minISO), f.maxISO)
        camera.setExposureModeCustom(duration: shutter, iso: iso, completionHandler: nil)
    }

    /// 快门固定后只剩 ISO 可调。按测光偏差逐步调整；到顶仍偏暗就报欠曝。只在录制前调用。
    func tuneExposure() {
        sessionQueue.async {
            guard let d = self.device, d.exposureMode == .custom, !d.isAdjustingExposure else { return }
            let offset = d.exposureTargetOffset
            guard abs(offset) > 0.25, (try? d.lockForConfiguration()) != nil else { return }
            self.applyShortShutter(d, iso: d.iso * pow(2, -offset * 0.7))
            d.unlockForConfiguration()
        }
    }

    /// 标定前锁定焦点和白平衡，之后不再变动。
    func lockOptics() {
        sessionQueue.async {
            guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
            if d.isFocusModeSupported(.locked) { d.focusMode = .locked }
            if d.isWhiteBalanceModeSupported(.locked) { d.whiteBalanceMode = .locked }
            d.unlockForConfiguration()
        }
    }

    /// 对准某一点重新对焦。点为设备坐标 0–1。
    func focus(at point: CGPoint) {
        sessionQueue.async {
            guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
            if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = point }
            if d.isFocusModeSupported(.autoFocus) { d.focusMode = .autoFocus }
            d.unlockForConfiguration()
        }
    }

    var status: CameraStatus {
        guard let d = device else { return CameraStatus() }
        let size = CMVideoFormatDescriptionGetDimensions(d.activeFormat.formatDescription), iso = Double(d.iso)
        let atLimit = d.iso >= d.activeFormat.maxISO * 0.98
        return CameraStatus(width: Int(size.width), height: Int(size.height), frameRate: purpose.frameRate, exposure: CMTimeGetSeconds(d.exposureDuration), iso: iso,
                            isUnderexposed: atLimit && d.exposureTargetOffset < -1.5, isInterrupted: session.isInterrupted,
                            note: "\(size.width)x\(size.height)@\(purpose.frameRate) binned=\(d.activeFormat.isVideoBinned) gdc=\(d.isGeometricDistortionCorrectionEnabled) zoom=\(d.videoZoomFactor)")
    }

    // MARK: 方向

    /// 当前画面要顺时针转多少度才是正的。
    private(set) var rotation: CGFloat = 90

    /// 预览和分析画面用同一个旋转角，屏幕上画的圈与分析帧才能一一对应。
    /// 240 fps 只录不分析，不转像素，改为在文件里记录方向，避免多一道处理造成丢帧。
    func setRotation(_ angle: CGFloat) {
        captureQueue.async { self.rotation = angle }
        sessionQueue.async {
            guard self.purpose != .jump else { return }
            guard let c = self.output.connection(with: .video), c.isVideoRotationAngleSupported(angle), c.videoRotationAngle != angle else { return }
            c.videoRotationAngle = angle
        }
    }

    static func orientation(angle: CGFloat) -> ViewOrientation {
        switch Int(angle.rounded()) {
        case 0: .landscapeRight
        case 180: .landscapeLeft
        case 270: .portraitUpsideDown
        default: .portrait
        }
    }

    // MARK: 中断

    private func observe() {
        let n = NotificationCenter.default
        observers = [
            n.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] _ in self?.onInterruption?("相机被其他应用占用或系统打断") },
            n.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] note in
                let e = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
                self?.onInterruption?("相机出错：\(e?.localizedDescription ?? "未知原因")")
            },
        ]
    }
    deinit { for o in observers { NotificationCenter.default.removeObserver(o) } }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) { onFrame?(sampleBuffer) }
    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) { onDrop?(sampleBuffer) }
}
