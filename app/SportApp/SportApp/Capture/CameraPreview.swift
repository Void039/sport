@preconcurrency import AVFoundation
import SwiftUI
import UIKit

/// 取景画面。完整显示不裁切，方便把手指位置换算成画面像素。
struct CameraPreview: UIViewRepresentable {
    let camera: CameraController
    /// 方向变化时回调。标定后方向一变，原标定就失效。
    var onRotation: (CGFloat) -> Void

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer.session = camera.session
        v.previewLayer.videoGravity = .resizeAspect
        return v
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        context.coordinator.onRotation = onRotation
        context.coordinator.attach(camera: camera, layer: view.previewLayer)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        var onRotation: ((CGFloat) -> Void)?
        private var rotation: AVCaptureDevice.RotationCoordinator?
        private var observation: NSKeyValueObservation?

        func attach(camera: CameraController, layer: AVCaptureVideoPreviewLayer) {
            guard rotation == nil, let device = camera.device else { return }
            let r = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
            rotation = r
            apply(r.videoRotationAngleForHorizonLevelPreview, camera, layer)
            observation = r.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self, weak camera, weak layer] r, _ in
                let angle = r.videoRotationAngleForHorizonLevelPreview
                Task { @MainActor in
                    guard let self, let camera, let layer else { return }
                    self.apply(angle, camera, layer)
                }
            }
        }

        private func apply(_ angle: CGFloat, _ camera: CameraController, _ layer: AVCaptureVideoPreviewLayer) {
            if let c = layer.connection, c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
            camera.setRotation(angle)
            onRotation?(angle)
        }
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
