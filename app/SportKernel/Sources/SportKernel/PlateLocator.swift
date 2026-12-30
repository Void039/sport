import Foundation

/// 8 位灰度图的借用视图。只在回调内同步使用，不得保存。
public struct GrayImage {
    public let base: UnsafePointer<UInt8>
    public let width: Int
    public let height: Int
    public let rowBytes: Int
    public init(base: UnsafePointer<UInt8>, width: Int, height: Int, rowBytes: Int) {
        self.base = base
        self.width = width
        self.height = height
        self.rowBytes = rowBytes
    }

    @inline(__always)
    func bilinear(_ x: Double, _ y: Double) -> Double? {
        guard x >= 0, y >= 0, x < Double(width - 1), y < Double(height - 1) else { return nil }
        let i = Int(x), j = Int(y), u = x - Double(i), v = y - Double(j)
        let p = base + j * rowBytes + i, q = p + rowBytes
        return (1 - v) * ((1 - u) * Double(p[0]) + u * Double(p[1])) + v * ((1 - u) * Double(q[0]) + u * Double(q[1]))
    }
}

/// 片面外缘。半径随方位角的二阶谐波足以描述小倾角下的椭圆。单位为分析帧像素，Y 向下。
public struct PlateOutline: Sendable, Codable, Equatable {
    public var cx: Double
    public var cy: Double
    public var radius: Double
    public var c2: Double
    public var s2: Double

    public init(cx: Double, cy: Double, radius: Double, c2: Double = 0, s2: Double = 0) {
        self.cx = cx
        self.cy = cy
        self.radius = radius
        self.c2 = c2
        self.s2 = s2
    }
    public func radius(at a: Double) -> Double { radius + c2 * cos(2 * a) + s2 * sin(2 * a) }
    /// 竖直投影高度。
    public var verticalDiameter: Double { 2 * radius(at: .pi / 2) }
}

public struct PlateFit: Sendable, Equatable {
    public var outline: PlateOutline
    public var inlierFraction: Double
    /// 四象限中至少有 4 条内点射线的个数。
    public var quadrants: Int
    public var rms: Double
    public var diameterRatio: Double
}

/// 沿径向找外缘，再用鲁棒最小二乘拟合。追踪时形状固定，只解平移和比例。
public struct PlateLocator: Sendable {
    public var rays = 72
    public var minimumContrast = 6.0
    public init() {}

    private struct Candidate { var offset: Double; var strength: Double }

    private func scan(_ image: GrayImage, _ g: PlateOutline, reach: Double) -> [[Candidate]] {
        (0..<rays).map { k in
            let a = 2 * .pi * (Double(k) + 0.5) / Double(rays), ca = cos(a), sa = sin(a), r0 = g.radius(at: a)
            let span = max(4.0, reach * r0), n = Int((2 * span / 0.5).rounded()) + 1
            var profile = [Double?](repeating: nil, count: n + 4)
            for i in 0..<(n + 4) {
                let r = r0 - span + 0.5 * Double(i - 2), x = g.cx + r * ca, y = g.cy + r * sa
                // 沿切向平均三点，相当于 Sobel 的平滑方向。
                guard let p = image.bilinear(x, y), let q = image.bilinear(x - sa, y + ca), let s = image.bilinear(x + sa, y - ca) else { continue }
                profile[i] = (2 * p + q + s) / 4
            }
            var grad = [Double](repeating: 0, count: n)
            for i in 0..<n { if let p = profile[i], let q = profile[i + 4] { grad[i] = q - p } }
            var out: [Candidate] = []
            for i in 1..<(n - 1) {
                let m = abs(grad[i])
                guard m >= minimumContrast, m >= abs(grad[i - 1]), m > abs(grad[i + 1]) else { continue }
                let (l, r) = (abs(grad[i - 1]), abs(grad[i + 1])), den = l - 2 * m + r
                let shift = den < 0 ? min(max(0.5 * (l - r) / den, -0.5), 0.5) : 0
                out.append(Candidate(offset: -span + 0.5 * (Double(i) + shift), strength: m))
            }
            return Array(out.sorted { $0.strength > $1.strength }.prefix(4))
        }
    }

    /// - Parameters:
    ///   - reach: 径向搜索范围占半径的比例。
    ///   - fixedShape: 追踪时为真，只解平移和整体比例。
    public func fit(_ image: GrayImage, guess: PlateOutline, reach: Double, fixedShape: Bool) -> PlateFit? {
        guard guess.radius >= 8 else { return nil }
        let candidates = scan(image, guess, reach: reach)
        let size = fixedShape ? 3 : 5
        var p = [Double](repeating: 0, count: 5), tolerance = max(3, reach * guess.radius * 0.6), used: [(Double, Double)] = []
        func basis(_ a: Double, _ r: Double) -> [Double] { [cos(a), sin(a), fixedShape ? r / guess.radius : 1, cos(2 * a), sin(2 * a)] }
        func model(_ b: [Double]) -> Double { (0..<size).reduce(0) { $0 + p[$1] * b[$1] } }

        for round in 0..<12 {
            var m = [[Double]](repeating: [Double](repeating: 0, count: size + 1), count: size)
            used.removeAll(keepingCapacity: true)
            for k in 0..<rays {
                let a = 2 * .pi * (Double(k) + 0.5) / Double(rays), b = basis(a, guess.radius(at: a)), e = model(b)
                // 首轮偏向强边缘，之后取离模型最近的边缘。
                let pick = round == 0 ? candidates[k].first : candidates[k].min { abs($0.offset - e) < abs($1.offset - e) }
                guard let c = pick else { continue }
                let residual = c.offset - e, u = residual / tolerance
                guard abs(u) < 1 else { continue }
                let w = (1 - u * u) * (1 - u * u)
                for i in 0..<size { for j in 0..<size { m[i][j] += w * b[i] * b[j] }; m[i][size] += w * b[i] * c.offset }
                used.append((a, residual))
            }
            guard used.count >= max(12, rays / 4), let s = LinearSystem.solve(m) else { return nil }
            for i in 0..<size { p[i] = s[i] }
            let spread = Stats.median(used.map { abs($0.1) }) * 1.4826
            tolerance = min(tolerance * 0.7, max(1.0, 4 * spread))
            tolerance = max(tolerance, 1.0)
        }
        // 最后按收敛后的模型统计内点。
        var inliers: [(Double, Double)] = []
        for k in 0..<rays {
            let a = 2 * .pi * (Double(k) + 0.5) / Double(rays), e = model(basis(a, guess.radius(at: a)))
            if let c = candidates[k].min(by: { abs($0.offset - e) < abs($1.offset - e) }), abs(c.offset - e) <= max(1.0, 0.01 * guess.radius) { inliers.append((a, c.offset - e)) }
        }
        guard !inliers.isEmpty else { return nil }
        let ratio = fixedShape ? 1 + p[2] / guess.radius : (guess.radius + p[2]) / guess.radius
        guard ratio > 0.5, ratio < 1.5 else { return nil }
        let outline = fixedShape
            ? PlateOutline(cx: guess.cx + p[0], cy: guess.cy + p[1], radius: guess.radius * ratio, c2: guess.c2 * ratio, s2: guess.s2 * ratio)
            : PlateOutline(cx: guess.cx + p[0], cy: guess.cy + p[1], radius: guess.radius + p[2], c2: guess.c2 + p[3], s2: guess.s2 + p[4])
        let quadrants = (0..<4).filter { q in inliers.filter { Int($0.0 / (.pi / 2)) % 4 == q }.count >= 4 }.count
        let rms = (inliers.reduce(0) { $0 + $1.1 * $1.1 } / Double(inliers.count)).squareRoot()
        return PlateFit(outline: outline, inlierFraction: Double(inliers.count) / Double(rays), quadrants: quadrants, rms: rms, diameterRatio: ratio)
    }

    /// 标定用的拟合：先粗后细，解完整形状。
    public func calibrate(_ image: GrayImage, drawn: PlateOutline) -> PlateFit? {
        guard let coarse = fit(image, guess: drawn, reach: 0.18, fixedShape: true) else { return nil }
        guard let fine = fit(image, guess: coarse.outline, reach: 0.06, fixedShape: false) else { return nil }
        return fit(image, guess: fine.outline, reach: 0.04, fixedShape: false)
    }
}
