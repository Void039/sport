import AVFoundation
import Observation
import SwiftUI
import UIKit

/// 只负责显示画面的播放器视图。完整显示不裁切，叠层才能对齐。
struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> SurfaceView {
        let v = SurfaceView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        return v
    }
    func updateUIView(_ view: SurfaceView, context: Context) { if view.playerLayer.player !== player { view.playerLayer.player = player } }

    final class SurfaceView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

/// 播放控制。时间一律换算成轨迹时间：首帧为零，裁剪后也不变。
@MainActor
@Observable
final class PlaybackModel {
    @ObservationIgnored let player: AVPlayer
    @ObservationIgnored private let offset: Double
    @ObservationIgnored private var observer: Any?
    private(set) var time: Double
    private(set) var isPlaying = false
    var rate: Float = 1 { didSet { if isPlaying { player.rate = rate } } }
    /// 当前文件能播放的轨迹时间范围。
    let range: ClosedRange<Double>

    init(url: URL, offset: Double, duration: Double) {
        self.offset = offset
        range = -min(offset, 0)...max(duration, -min(offset, 0) + 0.01)
        time = range.lowerBound
        player = AVPlayer(url: url)
        player.isMuted = true
        player.actionAtItemEnd = .pause
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                let s = CMTimeGetSeconds(t)
                if s.isFinite { self.time = s - self.offset }
                self.isPlaying = self.player.rate != 0
            }
        }
    }

    func stop() {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
    }

    func toggle() {
        if isPlaying { player.pause(); isPlaying = false } else {
            if time >= range.upperBound - 0.05 { seek(to: range.lowerBound) }
            player.playImmediately(atRate: rate)
            isPlaying = true
        }
    }

    func seek(to t: Double) {
        let c = min(max(t, range.lowerBound), range.upperBound)
        time = c
        player.seek(to: CMTime(seconds: c + offset, preferredTimescale: 240_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(_ seconds: Double) {
        player.pause()
        isPlaying = false
        seek(to: time + seconds)
    }
}

struct PlaybackControls: View {
    @Bindable var playback: PlaybackModel
    let frame: Double
    var body: some View {
        VStack(spacing: 6) {
            Slider(value: Binding(get: { playback.time }, set: { playback.seek(to: $0) }), in: playback.range)
                .accessibilityLabel("播放位置")
            HStack {
                Text(Format.seconds(playback.time)).monospacedDigit().font(.caption).frame(width: 60, alignment: .leading)
                Spacer()
                Button("上一帧", systemImage: "backward.frame.fill") { playback.step(-frame) }
                Button(playback.isPlaying ? "暂停" : "播放", systemImage: playback.isPlaying ? "pause.fill" : "play.fill") { playback.toggle() }
                    .font(.title2)
                    .padding(.horizontal, 12)
                Button("下一帧", systemImage: "forward.frame.fill") { playback.step(frame) }
                Spacer()
                Menu("\(playback.rate == 1 ? "1" : playback.rate == 0.5 ? "0.5" : "0.25")×") {
                    ForEach([1, 0.5, 0.25] as [Float], id: \.self) { r in Button(r == 1 ? "1×" : r == 0.5 ? "0.5×" : "0.25×") { playback.rate = r } }
                }
                .frame(width: 60, alignment: .trailing)
            }
            .labelStyle(.iconOnly)
        }
    }
}
