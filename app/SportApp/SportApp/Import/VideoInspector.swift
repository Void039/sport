@preconcurrency import AVFoundation
import SportKernel

enum VideoError: LocalizedError {
    case noTrack, unreadable(String), badTimeline, cancelled
    var errorDescription: String? {
        switch self {
        case .noTrack: "文件里没有可用的视频画面"
        case .unreadable(let s): "无法读取视频：\(s)"
        case .badTimeline: "视频的时间信息不完整，无法使用"
        case .cancelled: "已取消"
        }
    }
}

/// 视频的几何与真实采样时间。所有逐帧标记都以这里的时间轴为准。
struct VideoInfo: Sendable {
    var url: URL
    var encodedSize: Vector2
    var turn: QuarterTurn
    var timeline: Timeline
    var timing: MediaTimingReport
    var duration: Double

    var displaySize: Vector2 { turn.displaySize(encoded: encodedSize) }
    var frameCount: Int { timeline.ticks.count }
    /// 播放器时间。时间轴以首帧为零点，播放器以资产起点为零点。
    func playerTime(frame: Int) -> CMTime { CMTime(value: timeline.originTick + timeline.ticks[frame], timescale: timeline.timescale) }
    func seconds(frame: Int) -> Double { timeline.seconds(at: frame) }
    /// 离某一播放器时刻最近的帧。
    func frame(nearest t: CMTime) -> Int {
        let target = CMTimeGetSeconds(t) - Double(timeline.originTick) / Double(timeline.timescale)
        var lo = 0, hi = timeline.ticks.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if timeline.seconds(at: mid) < target { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, target - timeline.seconds(at: lo - 1) < timeline.seconds(at: lo) - target { return lo - 1 }
        return lo
    }
}

enum VideoInspector {
    /// 读出全部画面的呈现时间，不解码画面。
    static func inspect(_ url: URL) async throws -> VideoInfo {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw VideoError.noTrack }
        let (size, transform, segments, duration) = try await track.load(.naturalSize, .preferredTransform, .segments, .timeRange)
        guard let turn = QuarterTurn(a: transform.a, b: transform.b, c: transform.c, d: transform.d) else { throw VideoError.unreadable("画面方向不是 90° 的整数倍") }
        // 变速编辑会让某段的源时长与播放时长不同。
        let remapped = segments.contains { !$0.isEmpty && CMTimeCompare($0.timeMapping.source.duration, $0.timeMapping.target.duration) != 0 }

        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw VideoError.unreadable("不支持的格式") }
        reader.add(output)
        guard reader.startReading() else { throw VideoError.unreadable(reader.error?.localizedDescription ?? "未知原因") }
        var times: [SampleTime] = []
        while let b = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard CMSampleBufferGetNumSamples(b) > 0 else { continue }
            for i in 0..<CMSampleBufferGetNumSamples(b) {
                var info = CMSampleTimingInfo()
                guard CMSampleBufferGetSampleTimingInfo(b, at: i, timingInfoOut: &info) == noErr else { continue }
                let t = info.presentationTimeStamp
                guard t.isNumeric, t.timescale > 0 else { throw VideoError.badTimeline }
                times.append(SampleTime(tick: t.value, timescale: t.timescale))
            }
        }
        guard reader.status == .completed else { throw VideoError.unreadable(reader.error?.localizedDescription ?? "读取中断") }
        guard let timeline = try? Timeline(presentationTimes: times.sorted()) else { throw VideoError.badTimeline }
        return VideoInfo(url: url, encodedSize: Vector2(abs(size.width), abs(size.height)), turn: turn, timeline: timeline,
                         timing: MediaTimingReport(timeline: timeline, hasTimeRemap: remapped), duration: CMTimeGetSeconds(duration.duration))
    }
}

/// 逐帧取图。时间容差为零，保证取到的就是那一帧。
final class FrameLoader {
    private let generator: AVAssetImageGenerator
    private let info: VideoInfo
    init(info: VideoInfo) {
        self.info = info
        generator = AVAssetImageGenerator(asset: AVURLAsset(url: info.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
    }
    func image(frame: Int) async throws -> CGImage { try await generator.image(at: info.playerTime(frame: frame)).image }
}
