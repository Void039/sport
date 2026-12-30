import Foundation

public struct Vector2: Sendable, Codable, Equatable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    public func dot(_ o: Vector2) -> Double { x * o.x + y * o.y }
    public var length: Double { (x * x + y * y).squareRoot() }
}

/// 界面方向。用于把设备坐标下的重力换到分析帧。
public enum ViewOrientation: String, Sendable, Codable, CaseIterable {
    case portrait, portraitUpsideDown, landscapeLeft, landscapeRight

    /// 分析帧“向右”和“向下”在设备坐标（x 向右、y 向上）中的方向。
    var axes: (right: Vector2, down: Vector2) {
        switch self {
        case .portrait: (Vector2(1, 0), Vector2(0, -1))
        case .portraitUpsideDown: (Vector2(-1, 0), Vector2(0, 1))
        case .landscapeLeft: (Vector2(0, 1), Vector2(1, 0))
        case .landscapeRight: (Vector2(0, -1), Vector2(-1, 0))
        }
    }
}

public struct CameraAttitude: Sendable, Codable, Equatable {
    /// 分析帧像素坐标中的竖直向上单位向量，端正时为 (0, −1)。
    public var up: Vector2
    public var rollDegrees: Double
    public var pitchDegrees: Double

    /// 由设备重力方向（g 为单位，指向地面）计算。镜头几乎朝天或朝地时返回 nil。
    public init?(gravityX gx: Double, y gy: Double, z gz: Double, orientation: ViewOrientation) {
        let a = orientation.axes, g = Vector2(gx, gy)
        let v = Vector2(-g.dot(a.right), -g.dot(a.down)), n = v.length
        guard n > 0.2 else { return nil }
        up = Vector2(v.x / n, v.y / n)
        rollDegrees = atan2(up.x, -up.y) * 180 / .pi
        pitchDegrees = asin(min(max(gz / (n * n + gz * gz).squareRoot(), -1), 1)) * 180 / .pi
    }

    public static let level = CameraAttitude(up: Vector2(0, -1), roll: 0, pitch: 0)
    private init(up: Vector2, roll: Double, pitch: Double) { self.up = up; rollDegrees = roll; pitchDegrees = pitch }

    public func angle(to o: CameraAttitude) -> Double { max(abs(rollDegrees - o.rollDegrees), abs(pitchDegrees - o.pitchDegrees)) }
}

public enum PrecheckIssue: String, Sendable, Codable, CaseIterable {
    case roll, pitch, outsideSafeArea, exposureTooLong, underexposed, frameRateTooLow, plateNotFound, plateUnstable, plateIncomplete, tagTooSmall, tagInaccurate, lowStorage, thermal, noAttitude
    public var explanation: String {
        switch self {
        case .roll: "手机左右倾斜超过 5°"
        case .pitch: "手机前后倾斜超过 5°"
        case .outsideSafeArea: "杠铃片离画面边缘太近，请移到中央"
        case .exposureTooLong: "快门太慢，动作会拖影，请增加光线"
        case .underexposed: "画面太暗"
        case .frameRateTooLow: "实际帧率达不到要求"
        case .plateNotFound: "没有找到杠铃片外缘，请重新画圈"
        case .plateUnstable: "杠铃片没有静止，请等稳定后再标定"
        case .plateIncomplete: "杠铃片有一部分被挡住"
        case .tagTooSmall: "贴纸太小，请靠近或换大一号"
        case .tagInaccurate: "贴纸全程误差超过 2%，只能作对照"
        case .lowStorage: "剩余空间不足"
        case .thermal: "手机过热，请先降温"
        case .noAttitude: "没有姿态数据，请手动确认竖直方向"
        }
    }
}

public struct PrecheckInput: Sendable {
    public var attitude: CameraAttitude?
    public var center: Vector2?
    public var width: Double
    public var height: Double
    public var exposureSeconds: Double
    public var maximumExposure: Double
    public var isUnderexposed: Bool
    public var measuredFrameRate: Double?
    public var requiredFrameRate: Double
    public var freeBytes: Int64
    public var requiredBytes: Int64
    public var isThermallyLimited: Bool

    public init(attitude: CameraAttitude?, center: Vector2?, width: Double, height: Double, exposureSeconds: Double, maximumExposure: Double,
                isUnderexposed: Bool, measuredFrameRate: Double?, requiredFrameRate: Double, freeBytes: Int64, requiredBytes: Int64, isThermallyLimited: Bool) {
        self.attitude = attitude
        self.center = center
        self.width = width
        self.height = height
        self.exposureSeconds = exposureSeconds
        self.maximumExposure = maximumExposure
        self.isUnderexposed = isUnderexposed
        self.measuredFrameRate = measuredFrameRate
        self.requiredFrameRate = requiredFrameRate
        self.freeBytes = freeBytes
        self.requiredBytes = requiredBytes
        self.isThermallyLimited = isThermallyLimited
    }
}

public enum Precheck {
    public static func evaluate(_ i: PrecheckInput) -> [PrecheckIssue] {
        var out: [PrecheckIssue] = []
        if let a = i.attitude {
            if abs(a.rollDegrees) > 5 { out.append(.roll) }
            if abs(a.pitchDegrees) > 5 { out.append(.pitch) }
        } else { out.append(.noAttitude) }
        if let c = i.center, abs(c.x - i.width / 2) > 0.3 * i.width || abs(c.y - i.height / 2) > 0.3 * i.height { out.append(.outsideSafeArea) }
        if i.exposureSeconds > i.maximumExposure * 1.02 { out.append(.exposureTooLong) }
        if i.isUnderexposed { out.append(.underexposed) }
        if let f = i.measuredFrameRate, f < i.requiredFrameRate * 0.98 { out.append(.frameRateTooLow) }
        if i.freeBytes < i.requiredBytes { out.append(.lowStorage) }
        if i.isThermallyLimited { out.append(.thermal) }
        return out
    }
}

/// 固化一段标定的几何与质量。换镜头、画幅、方向或片面都要新建一段。
public struct CalibrationSnapshot: Sendable, Codable, Equatable, Identifiable {
    public enum Target: String, Sendable, Codable { case plate, aprilTag }
    public var id: UUID
    public var target: Target
    /// 片径或标签检测边实测长度（m）。
    public var physicalSize: Double
    public var outline: PlateOutline?
    public var metersPerPixel: Double
    /// 标签模式的像素到米单应性，行优先 3×3。
    public var homography: [Double]?
    public var origin: Vector2
    public var up: Vector2
    public var staticNoise: Double
    public var residualRatio: Double
    public var diameterVariation: Double
    public var isPrecheckOverridden: Bool
    public var isEngineeringOnly: Bool

    /// 像素到米：x 向右，y 竖直向上。
    public func meters(_ p: Vector2) -> Vector2 {
        if let h = homography {
            let a = Homography(h).apply(p), o = Homography(h).apply(origin), u = Homography(h).apply(Vector2(origin.x + up.x, origin.y + up.y))
            let d = Vector2(u.x - o.x, u.y - o.y), n = d.length, e = Vector2(d.x / n, d.y / n), q = Vector2(a.x - o.x, a.y - o.y)
            // 标签平面坐标与图像同向（Y 向下），右方向为竖直向上顺时针转 90°。
            return Vector2(q.dot(Vector2(-e.y, e.x)), q.dot(e))
        }
        let d = Vector2(p.x - origin.x, p.y - origin.y), right = Vector2(-up.y, up.x)
        return Vector2(metersPerPixel * d.dot(right), metersPerPixel * d.dot(up))
    }
}

/// 收集静置窗内的外圆拟合，给出比例尺与静置噪声。
public struct PlateCalibrator: Sendable {
    public static let minimumFrames = 15
    public static let recommendedFrames = 60
    private var fits: [(t: Double, fit: PlateFit)] = []
    public init() {}
    public var count: Int { fits.count }
    public mutating func add(t: Double, fit: PlateFit) { fits.append((t, fit)); if fits.count > 90 { fits.removeFirst() } }
    public mutating func reset() { fits.removeAll() }

    public func finish(plateDiameter D: Double, up: Vector2, isPrecheckOverridden: Bool = false) -> Result<CalibrationSnapshot, CalibrationFailure> {
        guard D > 0.1, D < 1 else { return .failure(CalibrationFailure([.plateNotFound])) }
        guard fits.count >= PlateCalibrator.minimumFrames else { return .failure(CalibrationFailure([.plateNotFound])) }
        let hs = fits.map(\.fit.outline.verticalDiameter), h = Stats.median(hs), scale = D / h
        let cv = Stats.populationSD(hs) / Stats.mean(hs)
        let rms = Stats.median(fits.map(\.fit.rms)) / h
        var issues: [PrecheckIssue] = []
        if fits.contains(where: { $0.fit.quadrants < 4 }) { issues.append(.plateIncomplete) }
        let cx = fits.map(\.fit.outline.cx), cy = fits.map(\.fit.outline.cy)
        let along = zip(cx, cy).map { scale * Vector2($0, $1).dot(up) }
        let travel = max(cx.max()! - cx.min()!, cy.max()! - cy.min()!) * scale
        let noise = Stats.detrendedSD(t: fits.map(\.t), y: along) ?? 0
        if cv > 0.01 || rms > 0.01 || travel > 0.01 { issues.append(.plateUnstable) }
        if !issues.isEmpty { return .failure(CalibrationFailure(issues)) }
        let o = PlateOutline(cx: Stats.median(cx), cy: Stats.median(cy), radius: Stats.median(fits.map(\.fit.outline.radius)),
                             c2: Stats.median(fits.map(\.fit.outline.c2)), s2: Stats.median(fits.map(\.fit.outline.s2)))
        return .success(CalibrationSnapshot(id: UUID(), target: .plate, physicalSize: D, outline: o, metersPerPixel: scale, homography: nil,
                                            origin: Vector2(o.cx, o.cy), up: up, staticNoise: noise, residualRatio: rms, diameterVariation: cv,
                                            isPrecheckOverridden: isPrecheckOverridden, isEngineeringOnly: false))
    }
}

public struct CalibrationFailure: Error, Sendable, Equatable {
    public var issues: [PrecheckIssue]
    public init(_ issues: [PrecheckIssue]) { self.issues = issues }
}

/// 平面单应性，行优先 3×3，h33 = 1。
public struct Homography: Sendable, Equatable {
    public var m: [Double]
    public init(_ m: [Double]) { precondition(m.count == 9); self.m = m }

    public init?(from src: [Vector2], to dst: [Vector2]) {
        guard src.count == 4, dst.count == 4 else { return nil }
        var a: [[Double]] = []
        for (p, q) in zip(src, dst) {
            a.append([p.x, p.y, 1, 0, 0, 0, -q.x * p.x, -q.x * p.y, q.x])
            a.append([0, 0, 0, p.x, p.y, 1, -q.y * p.x, -q.y * p.y, q.y])
        }
        guard let h = LinearSystem.solve(a) else { return nil }
        m = h + [1]
    }
    public func apply(_ p: Vector2) -> Vector2 {
        let w = m[6] * p.x + m[7] * p.y + m[8]
        return Vector2((m[0] * p.x + m[1] * p.y + m[2]) / w, (m[3] * p.x + m[4] * p.y + m[5]) / w)
    }
}

/// 贴纸对照模式的标定。角点次序为左上、右上、右下、左下。
public enum TagCalibration {
    public static let minimumEdgePixels = 24.0
    /// tag16h5 完整图案 8 格，检测边 6 格。
    public static func detectionEdge(printedPattern: Double) -> Double { printedPattern * 6 / 8 }
    /// 圆牌内能容纳的最大检测边。
    public static func maximumEdge(inDisc diameter: Double) -> Double { diameter / 2.0.squareRoot() * 6 / 8 }

    public static func shortestEdge(_ c: [Vector2]) -> Double {
        (0..<4).map { Vector2(c[($0 + 1) % 4].x - c[$0].x, c[($0 + 1) % 4].y - c[$0].y).length }.min() ?? 0
    }
    public static func center(_ c: [Vector2]) -> Vector2 {
        // 对角线交点。
        let (a, b, d, e) = (c[0], c[2], c[1], c[3])
        let r = Vector2(b.x - a.x, b.y - a.y), s = Vector2(e.x - d.x, e.y - d.y), den = r.x * s.y - r.y * s.x
        guard abs(den) > 1e-9 else { return Vector2((a.x + b.x) / 2, (a.y + b.y) / 2) }
        let t = ((d.x - a.x) * s.y - (d.y - a.y) * s.x) / den
        return Vector2(a.x + t * r.x, a.y + t * r.y)
    }

    /// - Parameter knownDistances: 行程内的已知距离，含近端、中点、远端。任一段误差超过 2% 时只作工程样本。
    public static func make(frames: [[Vector2]], edge: Double, up: Vector2, knownDistances: [(from: Vector2, to: Vector2, meters: Double)]) -> Result<CalibrationSnapshot, CalibrationFailure> {
        guard frames.count >= PlateCalibrator.minimumFrames, frames.allSatisfy({ $0.count == 4 }) else { return .failure(CalibrationFailure([.plateNotFound])) }
        let c = (0..<4).map { k in Vector2(Stats.median(frames.map { $0[k].x }), Stats.median(frames.map { $0[k].y })) }
        guard shortestEdge(c) >= minimumEdgePixels else { return .failure(CalibrationFailure([.tagTooSmall])) }
        let s = edge / 2
        guard let h = Homography(from: c, to: [Vector2(-s, -s), Vector2(s, -s), Vector2(s, s), Vector2(-s, s)]) else { return .failure(CalibrationFailure([.tagInaccurate])) }
        let worst = knownDistances.map { k -> Double in
            let a = h.apply(k.from), b = h.apply(k.to)
            return abs(Vector2(b.x - a.x, b.y - a.y).length / k.meters - 1)
        }.max()
        let o = center(c), centers = frames.map { center($0) }
        let mpp = edge / ((0..<4).map { Vector2(c[($0 + 1) % 4].x - c[$0].x, c[($0 + 1) % 4].y - c[$0].y).length }.reduce(0, +) / 4)
        let noise = Stats.populationSD(centers.map { mpp * $0.dot(up) })
        return .success(CalibrationSnapshot(id: UUID(), target: .aprilTag, physicalSize: edge, outline: nil, metersPerPixel: mpp, homography: h.m, origin: o, up: up,
                                            staticNoise: noise, residualRatio: worst ?? 1, diameterVariation: 0, isPrecheckOverridden: false,
                                            isEngineeringOnly: (worst ?? 1) > 0.02))
    }
}
