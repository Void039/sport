@preconcurrency import AVFoundation
import SportKernel
import Vision

/// 跟丢时用系统追踪器给出大致位置，帮助找回同一片杠铃片。
/// 它的中心不参与测速：正式位置一律来自外圆拟合。
final class VisionHint {
    private var lastGood: (buffer: CVPixelBuffer, box: CGRect)?
    private var handler: VNSequenceRequestHandler?
    private var observation: VNDetectedObjectObservation?

    /// 追踪正常时登记当前画面，只保留一帧，避免占住相机缓冲区。
    func remember(_ buffer: CVPixelBuffer, outline: PlateOutline) {
        handler = nil
        observation = nil
        // 以边长 0.4 倍片径的同心内核框作为目标。
        let w = Double(CVPixelBufferGetWidth(buffer)), h = Double(CVPixelBufferGetHeight(buffer)), s = 0.8 * outline.radius
        let box = CGRect(x: (outline.cx - s / 2) / w, y: 1 - (outline.cy + s / 2) / h, width: s / w, height: s / h)
        lastGood = (buffer, box.intersection(CGRect(x: 0, y: 0, width: 1, height: 1)))
    }

    func search(_ buffer: CVPixelBuffer) -> Vector2? {
        guard let start = lastGood, !start.box.isNull, !start.box.isEmpty else { return nil }
        let h = handler ?? VNSequenceRequestHandler()
        if handler == nil {
            let o = VNDetectedObjectObservation(boundingBox: start.box)
            guard run(h, o, on: start.buffer) else { return nil }
            handler = h
        }
        guard let o = observation, run(h, o, on: buffer), let found = observation, found.confidence > 0.3 else { return nil }
        let w = Double(CVPixelBufferGetWidth(buffer)), height = Double(CVPixelBufferGetHeight(buffer))
        return Vector2(found.boundingBox.midX * w, (1 - found.boundingBox.midY) * height)
    }

    private func run(_ h: VNSequenceRequestHandler, _ o: VNDetectedObjectObservation, on buffer: CVPixelBuffer) -> Bool {
        let r = VNTrackObjectRequest(detectedObjectObservation: o)
        r.trackingLevel = .accurate
        guard (try? h.perform([r], on: buffer)) != nil, let n = r.results?.first as? VNDetectedObjectObservation else { return false }
        observation = n
        return true
    }
}
