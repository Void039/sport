import Foundation
import Observation
import SportKernel
import SwiftUI
import UIKit

/// 录制页的状态。硬件和算法都在管线里，这里只接收结果并转发用户操作。
@MainActor
@Observable
final class RecordModel {
    enum Stage: Equatable { case starting, live, saving, failed(String) }

    @ObservationIgnored let camera = CameraController()
    @ObservationIgnored private let motion = MotionMonitor()
    @ObservationIgnored private let pipeline: RecordingPipeline
    @ObservationIgnored private let app: AppEnvironment
    @ObservationIgnored private let options: RecordOptions
    @ObservationIgnored private let exercise: WorkoutExercise
    @ObservationIgnored private var thermalObserver: NSObjectProtocol?
    @ObservationIgnored private var hasStarted = false

    private(set) var stage = Stage.starting
    private(set) var frame = PipelineFrame()
    private(set) var isCameraReady = false
    private(set) var reps: [RepResult] = []
    private(set) var lastLoss: Double?
    private(set) var lastSpoken: Announcement?
    private(set) var isLockLost = false
    private(set) var asksToEnd = false
    private(set) var hasReachedLoss = false
    private(set) var message: String?
    private(set) var finishedID: UUID?
    var circle: PlateOutline? { didSet { pipeline.draw(circle) } }

    init(app: AppEnvironment, exercise: WorkoutExercise, options: RecordOptions) {
        self.app = app
        self.exercise = exercise
        self.options = options
        pipeline = RecordingPipeline(camera: camera, motion: motion, announcer: app.announcer, journal: app.journal)
        pipeline.onFrame = { [weak self] f in self?.frame = f }
        pipeline.onEvent = { [weak self] e in self?.handle(e) }
    }

    // MARK: 生命周期

    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        UIApplication.shared.isIdleTimerDisabled = true
        motion.start()
        watchThermal()
        do {
            try await camera.start(.barbell(fps: options.frameRate, isOlympic: exercise.order == .olympic))
            isCameraReady = true
            stage = .live
        } catch { stage = .failed(error.localizedDescription) }
    }

    func stopEverything() {
        UIApplication.shared.isIdleTimerDisabled = false
        pipeline.tearDown()
        camera.stop()
        motion.stop()
        if let o = thermalObserver { NotificationCenter.default.removeObserver(o) }
        thermalObserver = nil
    }

    private func watchThermal() {
        func apply() {
            let s = ProcessInfo.processInfo.thermalState
            pipeline.setLowPower(s == .serious || s == .critical)
            if s == .critical, frame.isRecording { pipeline.stop(failure: "手机过热，已停止录制并保存现有数据") }
        }
        apply()
        thermalObserver = NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { apply() } }
    }

    // MARK: 操作

    func rotated(_ angle: CGFloat) { pipeline.setOrientation(CameraController.orientation(angle: angle)) }

    var needsCircle: Bool { !options.usesTag && !options.isVideoOnly }
    var isVideoOnly: Bool { options.isVideoOnly }
    var isTracking: Bool { frame.phase == .tracking }
    var blockingIssues: [PrecheckIssue] { frame.issues.filter { $0 == .lowStorage || $0 == .thermal || $0 == .frameRateTooLow } }
    var canRecord: Bool { !frame.isRecording && blockingIssues.isEmpty && (options.isVideoOnly || isTracking) }

    func calibrate() {
        message = nil
        pipeline.calibrate(options.target)
    }

    /// 预检没有全部通过时，由用户确认后带标记录制。
    func record() {
        let load = Load(options.weight ?? 0, app.store.profile.unit)
        let olympic = exercise.order == .olympic
        let setup = SetConfiguration(order: exercise.order, minimumROM: app.store.exercise(id: exercise.exerciseID)?.minimumROM ?? 0.15,
                                     historyROM: app.store.historyROM(exerciseKey: exercise.exerciseKey), announceMetric: options.announceMetric,
                                     velocityLossMetric: options.lossMetric, velocityLossThreshold: olympic ? nil : options.lossThreshold)
        let draft = SetDraft(workoutExerciseID: exercise.id, load: load, isWarmup: options.isWarmup, isMaximalIntent: options.isWarmup && options.isMaximal, includeInLVP: options.includeInLVP)
        reps = []
        lastLoss = nil
        lastSpoken = nil
        isLockLost = false
        asksToEnd = false
        hasReachedLoss = false
        message = nil
        // 录制写入器在后台读取训练动作，先把主界面的改动落盘。
        try? app.container.mainContext.save()
        pipeline.start(RecordingRequest(set: draft, setup: setup, isVideoOnly: options.isVideoOnly, isPrecheckOverridden: !frame.issues.isEmpty))
    }

    func stop() { pipeline.stop(); stage = .saving }
    func keepGoing() { asksToEnd = false; pipeline.continueSet() }

    // MARK: 事件

    private func handle(_ e: PipelineEvent) {
        switch e {
        case .calibrated: message = nil
        case .calibrationFailed(let issues): message = issues.map(\.explanation).joined(separator: "；")
        case .cameraMoved: message = frame.isRecording ? "手机被碰动，已停止测速。请把杠铃片静止片刻后重新标定" : "手机或画面方向变了，请重新标定"
        case .rotated: if circle != nil { circle = nil }
        case .finished(let id, let failure):
            if let failure, reps.isEmpty, app.store.recording(id: id) == nil { stage = .failed(failure) } else { finishedID = id }
        case .set(let s): handle(s)
        }
    }

    private func handle(_ e: SetEvent) {
        switch e {
        case .ready, .walked: break
        case .repSettled(let r, let loss, let spoken):
            reps.append(r)
            if let loss { lastLoss = loss }
            lastSpoken = spoken
            asksToEnd = false
        case .repRetracted(let id): reps.removeAll { $0.id == id }
        case .repIncomplete(let r): reps.append(r)
        case .velocityLossReached: hasReachedLoss = true
        case .lockLost: isLockLost = true
        case .reacquired: isLockLost = false
        case .askEndSet: asksToEnd = true
        case .autoStop: asksToEnd = false; stage = .saving
        }
    }
}
