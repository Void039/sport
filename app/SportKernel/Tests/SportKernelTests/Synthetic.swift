import Foundation
@testable import SportKernel

/// 可复现的随机数。
struct TestRandom {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func uniform() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / 9007199254740992
    }
    mutating func gauss() -> Double {
        var u = 0.0
        while u == 0 { u = uniform() }
        return (-2 * log(u)).squareRoot() * cos(2 * .pi * uniform())
    }
}

/// 由速度函数积分得到的位移曲线。
struct Motion {
    let t0: Double, h: Double, y: [Double]
    init(from t0: Double, to t1: Double, h: Double = 1e-4, velocity: (Double) -> Double) {
        let n = Int(((t1 - t0) / h).rounded())
        var ys = [0.0], prev = velocity(t0)
        ys.reserveCapacity(n + 1)
        for i in 1...n {
            let v = velocity(t0 + Double(i) * h)
            ys.append(ys[i - 1] + (prev + v) / 2 * h)
            prev = v
        }
        self.t0 = t0; self.h = h; y = ys
    }
    var end: Double { t0 + Double(y.count - 1) * h }
    func callAsFunction(_ t: Double) -> Double {
        let q = min(Double(y.count - 1) - 1e-9, max(0, (t - t0) / h)), i = Int(q)
        return y[i] + (q - Double(i)) * (y[i + 1] - y[i])
    }
}

/// 分段拼接的速度脚本，时间从 0 开始。
struct Script {
    private(set) var parts: [(duration: Double, v: (Double) -> Double)] = []
    var duration: Double { parts.reduce(0) { $0 + $1.duration } }
    mutating func hold(_ seconds: Double, _ v: Double = 0) { parts.append((seconds, { _ in v })) }
    /// 半正弦速度，位移为 `distance`（可为负）。
    mutating func half(_ seconds: Double, distance: Double) { parts.append((seconds, { distance * .pi / (2 * seconds) * sin(.pi * $0 / seconds) })) }
    /// 向心：V·x²(1−x)^q 归一化形状，行程 rom。
    @discardableResult
    mutating func lift(peak V: Double, q: Double = 1, rom: Double = 0.45) -> Double {
        let px = 2 / (2 + q), c = 1 / (px * px * pow(1 - px, q))
        let area = c * 2 / ((q + 1) * (q + 2) * (q + 3)), T = rom / (V * area)
        parts.append((T, { V * c * pow($0 / T, 2) * pow(1 - $0 / T, q) }))
        return T
    }
    func velocity(_ t: Double) -> Double {
        var u = t
        for p in parts { if u < p.duration { return u < 0 ? 0 : p.v(u) }; u -= p.duration }
        return 0
    }
    func motion() -> Motion { Motion(from: 0, to: duration + 0.5, velocity: velocity) }
}

enum Synthetic {
    /// 触地即起：前后都接离心段。时间零点为向心起点。
    static func touchAndGo(peak V: Double, duration T: Double) -> (motion: Motion, hint: Double, coarse: Double) {
        let rom = V * T * 6.75 / 12
        let vel: (Double) -> Double = { t in
            if t < 0 { return t > -1 ? -rom * .pi / 2 * sin(-.pi * t) : 0 }
            if t <= T { let x = t / T; return V * 6.75 * x * x * (1 - x) }
            return t < T + 1 ? -rom * .pi / 2 * sin(.pi * (t - T)) : 0
        }
        return (Motion(from: -1.5, to: T + 1, velocity: vel), hint(vel, -0.02, T), coarse(vel, T * 0.7, T))
    }
    static func hint(_ v: (Double) -> Double, _ a: Double, _ b: Double) -> Double { var t = a; while t < b, v(t) <= 0.05 { t += 1e-4 }; return t + 0.06 }
    static func coarse(_ v: (Double) -> Double, _ a: Double, _ b: Double) -> Double { var t = a; while t < b, v(t) > 0.04 { t += 1e-4 }; return t }

    /// 网格窗口。`start` 之后按相位偏移取样，时间整体平移到非负。
    static func window(_ m: Motion, start: Double, phase: Double, coarse: Double, tail: Double = 5.0 / 60, noise: Double = 0,
                       rng: inout TestRandom) -> (GridWindow, shift: Double) {
        let t0 = start + phase / 60, n = Int(((coarse + tail - t0) * 60 - 1e-9).rounded(.up)) + 1
        return (GridWindow(firstIndex: 0, y: (0..<n).map { m(t0 + Double($0) / 60) + (noise > 0 ? noise * rng.gauss() : 0) }), -t0)
    }

    /// 相机样本。`hz` 可取 60000/1001 等分数帧率。
    static func samples(_ m: Motion, hz: Double = 60, noise: Double = 0, drop: (Int) -> Bool = { _ in false },
                        x: (Double) -> Double = { _ in 0 }, seed: UInt64 = 1) -> [TrackSample] {
        var rng = TestRandom(seed), out: [TrackSample] = [], i = 0
        while Double(i) / hz <= m.end {
            let t = Double(i) / hz, time = SampleTime(tick: Int64((t * 1_000_000).rounded()), timescale: 1_000_000)
            let e = noise > 0 ? noise * rng.gauss() : 0, ex = noise > 0 ? noise * rng.gauss() : 0
            out.append(drop(i) ? TrackSample(time: time, state: .missing, flags: .noDetection)
                       : TrackSample(time: time, state: .measured, x: x(t) + ex, y: m(t) + e, confidence: 0.9))
            i += 1
        }
        return out
    }

    static func run(_ samples: [TrackSample], _ setup: SetConfiguration) -> (SetEngine, [SetEvent]) {
        var e = SetEngine(setup: setup), events: [SetEvent] = []
        for s in samples { events += e.ingest(s) }
        events += e.finish()
        return (e, events)
    }
}

extension Array where Element == SetEvent {
    var settled: [RepResult] { compactMap { if case .repSettled(let r, _, _) = $0 { r } else { nil } } }
    var spoken: [Announcement] { compactMap { if case .repSettled(_, _, let a?) = $0 { a } else { nil } } }
    var retracted: Int { filter { if case .repRetracted = $0 { true } else { false } }.count }
    var incomplete: Int { filter { if case .repIncomplete = $0 { true } else { false } }.count }
}
