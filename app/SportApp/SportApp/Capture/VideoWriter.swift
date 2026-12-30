@preconcurrency import AVFoundation
import SportKernel

enum VideoWriterError: LocalizedError {
    case cannotStart(String), failed(String), empty
    var errorDescription: String? {
        switch self {
        case .cannotStart(let s): "无法开始写入视频：\(s)"
        case .failed(let s): "视频写入失败：\(s)"
        case .empty: "没有写入任何画面"
        }
    }
}

/// 把相机画面写成 HEVC 视频，没有音轨。所有方法都在同一个队列调用。
final class VideoWriter {
    /// 240000 能精确表示 60、120、240 以及 240000/1001 等帧率。
    static let timescale: CMTimeScale = 240_000

    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    let url: URL
    private(set) var firstTime: CMTime?
    private(set) var lastTime: CMTime?
    private(set) var frameCount = 0
    private(set) var skippedFrames = 0

    /// - Parameter rotation: 播放时要顺时针转多少度。画面本身已转正时为 0。
    init(url: URL, width: Int, height: Int, frameRate: Int, rotation: CGFloat = 0) throws {
        self.url = url
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieTimeScale = VideoWriter.timescale
        // 每 2 秒落一次索引，异常退出时已写部分仍可打开。
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: VideoWriter.settings(width: width, height: height, frameRate: frameRate))
        input.expectsMediaDataInRealTime = true
        input.mediaTimeScale = VideoWriter.timescale
        if rotation != 0 { input.transform = CGAffineTransform(rotationAngle: rotation * .pi / 180) }
        guard writer.canAdd(input) else { throw VideoWriterError.cannotStart("不支持的编码设置") }
        writer.add(input)
        guard writer.startWriting() else { throw VideoWriterError.cannotStart(writer.error?.localizedDescription ?? "未知原因") }
    }

    static func settings(width: Int, height: Int, frameRate: Int) -> [String: Any] {
        [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
         AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitRate(width: width, height: height, frameRate: frameRate),
                                           AVVideoExpectedSourceFrameRateKey: frameRate, AVVideoMaxKeyFrameIntervalDurationKey: 1, AVVideoAllowFrameReorderingKey: false] as [String: Any]]
    }
    static func bitRate(width: Int, height: Int, frameRate: Int) -> Int { Int(Double(width * height * frameRate) * 0.1) }
    /// 估算录制所需空间，另留裁剪时的临时副本。
    static func bytesNeeded(width: Int, height: Int, frameRate: Int, seconds: Double) -> Int64 {
        Int64(Double(bitRate(width: width, height: height, frameRate: frameRate)) / 8 * seconds * 2)
    }

    var error: String? { writer.status == .failed ? (writer.error?.localizedDescription ?? "未知原因") : nil }

    func append(_ buffer: CMSampleBuffer) {
        guard writer.status == .writing else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(buffer)
        if firstTime == nil {
            writer.startSession(atSourceTime: t)
            firstTime = t
        }
        // 编码器忙时跳过，绝不阻塞追踪。
        guard input.isReadyForMoreMediaData else { skippedFrames += 1; return }
        if input.append(buffer) { frameCount += 1; lastTime = t } else { skippedFrames += 1 }
    }

    func finish() async throws -> FinishedFile {
        guard writer.status == .writing, frameCount > 0 else {
            let reason = error
            writer.cancelWriting()
            throw reason.map { VideoWriterError.failed($0) } ?? VideoWriterError.empty
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw VideoWriterError.failed(writer.error?.localizedDescription ?? "未知原因") }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return FinishedFile(bytes: Int64(size), originTick: firstTime?.value ?? 0, timescale: firstTime?.timescale ?? 0, timing: nil)
    }
}
