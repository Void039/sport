@preconcurrency import AVFoundation
import SportKernel

/// 按源帧裁剪并重新编码。新文件写好、核对过帧数和时间后才交给调用方替换。
enum VideoTrimmer {
    struct Output: Sendable {
        var fileName: String
        var bytes: Int64
        /// 新片首帧在原片中的相对秒数。
        var firstSourceSeconds: Double
        var lastSourceSeconds: Double
    }

    static func trim(_ url: URL, start: Double, end: Double) async throws -> Output {
        let info = try await VideoInspector.inspect(url)
        let kept = info.timeline.ticks.indices.filter { info.seconds(frame: $0) >= start && info.seconds(frame: $0) < end }
        guard let a = kept.first, let z = kept.last, kept.count > 10 else { throw VideoError.badTimeline }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw VideoError.noTrack }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        // 右端多读一点，再按时间逐帧筛，避免边界帧被读取器取舍。
        reader.timeRange = CMTimeRange(start: info.playerTime(frame: a), end: CMTimeAdd(info.playerTime(frame: z), CMTime(value: 1, timescale: 10)))

        let name = MediaLibrary.newFileName(), target = MediaLibrary.url(name)
        let writer = try AVAssetWriter(outputURL: target, fileType: .mov)
        writer.movieTimeScale = info.timeline.timescale
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: VideoWriter.settings(width: Int(info.encodedSize.x), height: Int(info.encodedSize.y), frameRate: info.timing.tier?.rawValue ?? 60))
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = info.timeline.timescale
        writer.add(input)
        do {
            guard reader.startReading() else { throw VideoError.unreadable(reader.error?.localizedDescription ?? "未知原因") }
            guard writer.startWriting() else { throw VideoWriterError.cannotStart(writer.error?.localizedDescription ?? "未知原因") }
            let first = info.playerTime(frame: a), last = info.playerTime(frame: z)
            writer.startSession(atSourceTime: first)
            var count = 0
            while let b = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                let t = CMSampleBufferGetPresentationTimeStamp(b)
                if CMTimeCompare(t, first) < 0 || CMTimeCompare(t, last) > 0 { continue }
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw VideoWriterError.failed(writer.error?.localizedDescription ?? "写入中断") }
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                guard input.append(b) else { throw VideoWriterError.failed(writer.error?.localizedDescription ?? "写入中断") }
                count += 1
            }
            guard reader.status == .completed else { throw VideoError.unreadable(reader.error?.localizedDescription ?? "读取中断") }
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else { throw VideoWriterError.failed(writer.error?.localizedDescription ?? "写入中断") }

            // 核对：帧数一致，每一帧相对首帧的时间与原片相差不到 1 毫秒。
            let made = try await VideoInspector.inspect(target)
            guard count == kept.count, made.frameCount == kept.count,
                  zip(made.timeline.ticks.indices, kept).allSatisfy({ abs(made.seconds(frame: $0) - (info.seconds(frame: $1) - info.seconds(frame: a))) < 0.001 })
            else { throw VideoWriterError.failed("裁剪结果与原片对不上，已保留原片") }
        } catch {
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            MediaLibrary.remove(name)
            throw error
        }
        return Output(fileName: name, bytes: MediaLibrary.size(name), firstSourceSeconds: info.seconds(frame: a), lastSourceSeconds: info.seconds(frame: z))
    }
}
