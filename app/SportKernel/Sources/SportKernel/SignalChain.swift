import Foundation

/// 60 Hz 结算网格上的双程 7 Hz 低通、抗混叠降采样与差分。
public enum SignalChain {
    struct Biquad: Sendable { var b0, b1, b2, a1, a2: Double }

    /// 双程合成后在 7 Hz 处幅值为 1/√2 的二阶 Butterworth 单程系数。
    static let lowpass: Biquad = {
        let hz = 60.0, target = 7.0
        let fc = hz / .pi * atan(tan(target * .pi / hz) / pow(2.0.squareRoot() - 1, 0.25))
        let k = tan(.pi * fc / hz), norm = 1 / (1 + 2.0.squareRoot() * k + k * k)
        let b0 = k * k * norm
        return Biquad(b0: b0, b1: 2 * b0, b2: b0, a1: 2 * (k * k - 1) * norm, a2: (1 - 2.0.squareRoot() * k + k * k) * norm)
    }()

    static let firTaps: [Double] = [-1, 0, 9, 16, 9, 0, -1].map { $0 / 32 }

    private static func pass(_ x: [Double]) -> [Double] {
        let f = lowpass, c = x[0]
        // 以首值稳态初始化，直流增益为 1。
        var z2 = (f.b2 - f.a2) * c
        var z1 = (f.b1 - f.a1) * c + z2
        return x.map { xn in
            let yn = f.b0 * xn + z1
            z1 = f.b1 * xn - f.a1 * yn + z2
            z2 = f.b2 * xn - f.a2 * yn
            return yn
        }
    }

    /// 首尾奇反射延拓，正反各滤一次，两程都结束后才去掉填充。不足 13 点返回 nil。
    public static func zeroPhaseLowpass(_ y: [Double], pad: Int = 12) -> [Double]? {
        let n = y.count
        guard n > pad else { return nil }
        var x = [Double]()
        x.reserveCapacity(n + 2 * pad)
        for i in stride(from: pad, to: 0, by: -1) { x.append(2 * y[0] - y[i]) }
        x.append(contentsOf: y)
        for i in 1...pad { x.append(2 * y[n - 1] - y[n - 1 - i]) }
        let once = pass(x)
        let twice = Array(pass(Array(once.reversed())).reversed())
        return Array(twice[pad..<(pad + n)])
    }

    /// 二倍降采样。输入首样本必须落在偶数网格上，只保留偶数样本；窗口边缘奇反射。
    static func halve(_ y: [Double]) -> [Double] {
        let n = y.count
        func at(_ i: Int) -> Double {
            if i < 0 { return 2 * y[0] - y[min(-i, n - 1)] }
            if i >= n { return 2 * y[n - 1] - y[max(2 * (n - 1) - i, 0)] }
            return y[i]
        }
        return stride(from: 0, to: n, by: 2).map { c in
            var s = 0.0
            for (k, w) in firTaps.enumerated() where w != 0 { s += w * at(c + k - 3) }
            return s
        }
    }

    public static func velocity(_ y: [Double], step: Double) -> [Double] {
        var v = [Double](repeating: .nan, count: y.count)
        for i in 1..<max(y.count - 1, 1) where y.count > 2 { v[i] = (y[i + 1] - y[i - 1]) / (2 * step) }
        return v
    }

    public static func acceleration(_ y: [Double], step: Double) -> [Double] {
        var a = [Double](repeating: .nan, count: y.count)
        for i in 1..<max(y.count - 1, 1) where y.count > 2 { a[i] = (y[i + 1] - 2 * y[i] + y[i - 1]) / (step * step) }
        return a
    }

    private static let impulse: [Double] = {
        var x = [Double](repeating: 0, count: 241)
        x[120] = 1
        return zeroPhaseLowpass(x)!
    }()

    /// 位移噪声经滤波与二次差分后的放大系数，约 621.6 s⁻²。
    public static let accelerationNoiseGain: Double = {
        let a = acceleration(impulse, step: 1.0 / 60)
        return a.dropFirst().dropLast().reduce(0) { $0 + $1 * $1 }.squareRoot()
    }()

    /// 白噪声经（1 − 滤波）后的标准差比例，约 0.801。
    public static let residualNoiseRatio: Double = {
        impulse.enumerated().reduce(0) { s, e in
            let d = (e.offset == 120 ? 1.0 : 0.0) - e.element
            return s + d * d
        }.squareRoot()
    }()
}

enum Stats {
    static func mean(_ x: [Double]) -> Double { x.reduce(0, +) / Double(x.count) }
    static func populationSD(_ x: [Double]) -> Double {
        let m = mean(x)
        return (x.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(x.count)).squareRoot()
    }
    static func median(_ x: [Double]) -> Double {
        let s = x.sorted(), n = s.count
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }
    /// 去除线性趋势后的标准差，自由度 n − 2。
    static func detrendedSD(t: [Double], y: [Double]) -> Double? {
        guard t.count == y.count, t.count >= 3 else { return nil }
        let mt = mean(t), my = mean(y)
        let sxx = t.reduce(0) { $0 + ($1 - mt) * ($1 - mt) }
        guard sxx > 0 else { return nil }
        let sxy = zip(t, y).reduce(0) { $0 + ($1.0 - mt) * ($1.1 - my) }
        let k = sxy / sxx
        let ss = zip(t, y).reduce(0) { s, p in
            let r = p.1 - my - k * (p.0 - mt)
            return s + r * r
        }
        return (ss / Double(t.count - 2)).squareRoot()
    }
}
