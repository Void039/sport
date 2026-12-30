@preconcurrency import AVFoundation
import SportKernel

/// 一次播报的分段耗时，毫秒。声学起音仍需外部录音测量。
struct AudioTiming: Sendable {
    var route: String
    var requestToActive: Double?
    /// 含系统报告的输出延迟，属于估计值。
    var requestToRender: Double?
    var note: String
}

/// 低延迟播报。平时不占用音频会话，播报时才激活并压低他人音乐，播完立即释放。
final class Announcer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "sport.audio", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    let clips = VoiceClips()
    private var generation = 0
    private var isUrgentPlaying = false
    private var observers: [NSObjectProtocol] = []
    var onTiming: (@Sendable (AudioTiming) -> Void)?

    init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: clips.format)
        guard Platform.canCapture else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers, .duckOthers])
        let n = NotificationCenter.default
        // 来电或切换耳机时，过期的播报直接作废。
        observers = [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification].map { name in
            n.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                if name == AVAudioSession.routeChangeNotification {
                    let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt, reason = raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
                    guard reason == .oldDeviceUnavailable || reason == .newDeviceAvailable else { return }
                }
                guard let self else { return }
                self.queue.async { self.stopNow() }
            }
        }
    }
    deinit { for o in observers { NotificationCenter.default.removeObserver(o) } }

    func prepare() async {
        await clips.prepare()
        queue.async { self.engine.prepare() }
    }

    var routeName: String { AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portName).joined(separator: " + ") }
    var isBluetooth: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { [.bluetoothA2DP, .bluetoothLE, .bluetoothHFP].contains($0.portType) }
    }

    func play(_ tokens: [VoiceToken], isUrgent: Bool = false) {
        guard Platform.canCapture else { return }
        let requested = DispatchTime.now().uptimeNanoseconds
        queue.async { self.run(tokens, isUrgent: isUrgent, requested: requested) }
    }

    private func run(_ tokens: [VoiceToken], isUrgent: Bool, requested: UInt64) {
        // 失锁音优先，不被普通播报打断。
        if isUrgentPlaying && !isUrgent { return report("失锁音播放中，已跳过", requested, active: nil) }
        guard let buffer = clips.joined(tokens) else { return report("提示音未就绪", requested, active: nil) }
        generation += 1
        let mine = generation, session = AVAudioSession.sharedInstance()
        do {
            player.stop()
            try session.setActive(true)
            if !engine.isRunning { try engine.start() }
            let active = DispatchTime.now().uptimeNanoseconds
            isUrgentPlaying = isUrgent
            player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
                guard let self else { return }
                self.queue.async { if self.generation == mine { self.stopNow() } }
            }
            player.play()
            report("", requested, active: active)
        } catch {
            isUrgentPlaying = false
            report("播报失败：\(error.localizedDescription)", requested, active: nil)
        }
    }

    private func stopNow() {
        generation += 1
        isUrgentPlaying = false
        player.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func report(_ note: String, _ requested: UInt64, active: UInt64?) {
        let session = AVAudioSession.sharedInstance()
        let a = active.map { Double($0 - requested) / 1e6 }, b = Double(DispatchTime.now().uptimeNanoseconds - requested) / 1e6
        onTiming?(AudioTiming(route: routeName, requestToActive: a, requestToRender: a.map { _ in b + (session.outputLatency + session.ioBufferDuration) * 1000 }, note: note))
    }
}
