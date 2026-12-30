import CoreMotion
import Foundation
import SportKernel

/// 100 Hz 重力方向。用于竖直基准、倾斜预检和判断手机是否被碰动。
final class MotionMonitor: @unchecked Sendable {
    private let manager = CMMotionManager()
    private let queue = OperationQueue()
    private let lock = NSLock()
    private var gravity: (x: Double, y: Double, z: Double)?

    init() { queue.maxConcurrentOperationCount = 1; queue.qualityOfService = .userInitiated }

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 0.01
        manager.startDeviceMotionUpdates(to: queue) { [weak self] m, _ in
            guard let self, let g = m?.gravity else { return }
            self.lock.lock()
            self.gravity = (g.x, g.y, g.z)
            self.lock.unlock()
        }
    }
    func stop() {
        manager.stopDeviceMotionUpdates()
        lock.lock(); gravity = nil; lock.unlock()
    }

    func attitude(_ orientation: ViewOrientation) -> CameraAttitude? {
        lock.lock(); defer { lock.unlock() }
        return gravity.flatMap { CameraAttitude(gravityX: $0.x, y: $0.y, z: $0.z, orientation: orientation) }
    }
}
