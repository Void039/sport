@preconcurrency import AVFoundation
import SportKernel

/// 240 fps 跳跃录制：只写视频，不做实时分析。写完后重新读取真实时间轴。
final class PlainRecorder: @unchecked Sendable {
    private let camera: CameraController
    private var writer: VideoWriter?
    private var fileName: String?
    private var wantsStart = false
    private var frames = 0
    private var dropped = 0

    init(camera: CameraController) {
        self.camera = camera
        camera.onFrame = { [weak self] in self?.handle($0) }
        camera.onDrop = { [weak self] _ in if self?.writer != nil { self?.dropped += 1 } }
    }

    func start() { camera.captureQueue.async { self.wantsStart = true } }

    private func handle(_ b: CMSampleBuffer) {
        frames += 1
        if wantsStart, let p = CMSampleBufferGetImageBuffer(b) {
            wantsStart = false
            dropped = 0
            let name = MediaLibrary.newFileName()
            if let w = try? VideoWriter(url: MediaLibrary.url(name), width: CVPixelBufferGetWidth(p), height: CVPixelBufferGetHeight(p), frameRate: 240, rotation: camera.rotation) { writer = w; fileName = name }
        }
        if let writer { writer.append(b) } else if frames % 24 == 0 { camera.tuneExposure() }
    }

    /// 停止并返回文件名。失败时抛错，不留下打不开的文件。
    func stop() async throws -> String {
        let (w, name): (VideoWriter?, String?) = await withCheckedContinuation { c in
            camera.captureQueue.async {
                let out = (self.writer, self.fileName)
                self.writer = nil
                self.fileName = nil
                self.wantsStart = false
                c.resume(returning: out)
            }
        }
        guard let w, let name else { throw VideoWriterError.empty }
        do { _ = try await w.finish() } catch { MediaLibrary.remove(name); throw error }
        return name
    }
}
