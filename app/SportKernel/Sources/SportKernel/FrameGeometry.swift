import Foundation

/// 等比完整显示（可能有黑边）时，视图坐标与分析帧像素的互换。
public struct AspectFitMapping: Sendable, Equatable {
    public let scale: Double
    public let offset: Vector2

    public init?(content: Vector2, container: Vector2) {
        guard content.x > 0, content.y > 0, container.x > 0, container.y > 0 else { return nil }
        scale = min(container.x / content.x, container.y / content.y)
        offset = Vector2((container.x - content.x * scale) / 2, (container.y - content.y * scale) / 2)
    }
    public func toView(_ p: Vector2) -> Vector2 { Vector2(p.x * scale + offset.x, p.y * scale + offset.y) }
    public func toContent(_ p: Vector2) -> Vector2 { Vector2((p.x - offset.x) / scale, (p.y - offset.y) / scale) }
    public func toView(length: Double) -> Double { length * scale }
    public func toContent(length: Double) -> Double { length / scale }
}

/// 编码帧到显示帧的顺时针旋转。导入的竖拍视频常以横向编码。
public enum QuarterTurn: Int, Sendable, Codable, CaseIterable {
    case none = 0, right = 90, half = 180, left = 270

    /// 由轨道方向矩阵的线性部分识别。含镜像或任意角度时返回 nil。
    public init?(a: Double, b: Double, c: Double, d: Double) {
        func near(_ x: Double, _ y: Double) -> Bool { abs(x - y) < 1e-3 }
        if near(a, 1), near(b, 0), near(c, 0), near(d, 1) { self = .none }
        else if near(a, 0), near(b, 1), near(c, -1), near(d, 0) { self = .right }
        else if near(a, -1), near(b, 0), near(c, 0), near(d, -1) { self = .half }
        else if near(a, 0), near(b, -1), near(c, 1), near(d, 0) { self = .left }
        else { return nil }
    }

    /// 编码尺寸为 `size` 时的显示尺寸。
    public func displaySize(encoded size: Vector2) -> Vector2 { self == .right || self == .left ? Vector2(size.y, size.x) : size }

    public func toDisplay(_ p: Vector2, encoded s: Vector2) -> Vector2 {
        switch self {
        case .none: p
        case .right: Vector2(s.y - p.y, p.x)
        case .half: Vector2(s.x - p.x, s.y - p.y)
        case .left: Vector2(p.y, s.x - p.x)
        }
    }
    public func toEncoded(_ q: Vector2, encoded s: Vector2) -> Vector2 {
        switch self {
        case .none: q
        case .right: Vector2(q.y, s.y - q.x)
        case .half: Vector2(s.x - q.x, s.y - q.y)
        case .left: Vector2(s.x - q.y, q.x)
        }
    }
    /// 显示帧里的方向换到编码帧。
    public func directionToEncoded(_ d: Vector2) -> Vector2 {
        let o = toEncoded(Vector2(0, 0), encoded: Vector2(0, 0)), p = toEncoded(d, encoded: Vector2(0, 0))
        return Vector2(p.x - o.x, p.y - o.y)
    }
}

/// 用几块静止背景判断手机有没有被碰动。
public struct BackgroundMonitor: Sendable {
    private struct Patch: Sendable { var x: Int, y: Int; var pixels: [UInt8] }
    static let side = 24
    private var patches: [Patch] = []
    private let reach: Int
    /// 位移超过画面短边的 1% 视为移动。
    public let limit: Double

    public var isUsable: Bool { patches.count >= 4 }

    /// - Parameter avoid: 杠铃片行程覆盖的竖直带，左右各留余量。
    public init(_ image: GrayImage, avoidX: ClosedRange<Double>) {
        let short = Double(min(image.width, image.height)), s = BackgroundMonitor.side
        limit = short * 0.01
        reach = Int((short * 0.015).rounded(.up))
        var found: [(Double, Patch)] = []
        let cols = 8, rows = 6
        for r in 0..<rows {
            for c in 0..<cols {
                let x = reach + (image.width - 2 * reach - s) * c / (cols - 1), y = reach + (image.height - 2 * reach - s) * r / (rows - 1)
                guard x >= 0, y >= 0, !(Double(x) < avoidX.upperBound && Double(x + s) > avoidX.lowerBound) else { continue }
                var px = [UInt8]()
                px.reserveCapacity(s * s)
                for j in 0..<s { for i in 0..<s { px.append(image.base[(y + j) * image.rowBytes + x + i]) } }
                // 两个方向都要有纹理，否则位移不可辨。
                var gx = 0.0, gy = 0.0
                for j in 0..<(s - 1) { for i in 0..<(s - 1) {
                    let p = Double(px[j * s + i]), dx = Double(px[j * s + i + 1]) - p, dy = Double(px[(j + 1) * s + i]) - p
                    gx += dx * dx; gy += dy * dy
                } }
                let score = min(gx, gy) / Double(s * s)
                if score > 12 { found.append((score, Patch(x: x, y: y, pixels: px))) }
            }
        }
        patches = found.sorted { $0.0 > $1.0 }.prefix(8).map(\.1)
    }

    /// 背景整体位移（像素）。可用块不足时返回 nil。
    public func displacement(_ image: GrayImage) -> Double? {
        guard isUsable else { return nil }
        let s = BackgroundMonitor.side
        var dx: [Double] = [], dy: [Double] = []
        for p in patches {
            var best = (Int.max, 0, 0)
            for v in stride(from: -reach, through: reach, by: 1) {
                for u in stride(from: -reach, through: reach, by: 1) {
                    var sum = 0
                    for j in stride(from: 0, to: s, by: 3) {
                        let row = image.base + (p.y + v + j) * image.rowBytes + p.x + u
                        for i in stride(from: 0, to: s, by: 3) { sum += abs(Int(row[i]) - Int(p.pixels[j * s + i])) }
                        if sum >= best.0 { break }
                    }
                    if sum < best.0 { best = (sum, u, v) }
                }
            }
            dx.append(Double(best.1)); dy.append(Double(best.2))
        }
        return Vector2(Stats.median(dx), Stats.median(dy)).length
    }
}
