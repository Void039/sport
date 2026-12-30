import Foundation

/// 相对录制原点的有理数时间。只用整数保存，比较时不经过浮点（技术规范 §1.3）。
public struct SampleTime: Sendable, Hashable, Codable, Comparable {
    public let tick: Int64
    public let timescale: Int32

    public init(tick: Int64, timescale: Int32) {
        precondition(timescale > 0, "时基必须为正")
        self.tick = tick
        self.timescale = timescale
    }

    public var seconds: Double { Double(tick) / Double(timescale) }

    public static func < (a: SampleTime, b: SampleTime) -> Bool {
        if a.timescale == b.timescale { return a.tick < b.tick }
        let l = a.tick.multipliedFullWidth(by: Int64(b.timescale))
        let r = b.tick.multipliedFullWidth(by: Int64(a.timescale))
        return l.high != r.high ? l.high < r.high : l.low < r.low
    }

    public static func == (a: SampleTime, b: SampleTime) -> Bool { !(a < b) && !(b < a) }

    public func hash(into hasher: inout Hasher) {
        let g = SampleTime.gcd(tick.magnitude, UInt64(timescale))
        hasher.combine(tick / Int64(g))
        hasher.combine(Int64(timescale) / Int64(g))
    }

    static func gcd(_ a: UInt64, _ b: UInt64) -> UInt64 {
        var (a, b) = (a, b)
        while b != 0 { (a, b) = (b, a % b) }
        return max(a, 1)
    }
}

public enum TimelineError: Error, Equatable, Sendable {
    case empty
    case incompatibleTimescales
    case overflow
}

/// 把源呈现时间整理成单一时基、以首帧为原点、严格递增的刻度序列。
public struct Timeline: Sendable, Equatable {
    public let timescale: Int32
    /// 首帧在源时间轴上的刻度，仅用于追溯。
    public let originTick: Int64
    public let ticks: [Int64]
    public let droppedDuplicates: Int

    public init(presentationTimes: [SampleTime]) throws {
        guard let first = presentationTimes.first else { throw TimelineError.empty }
        var scale = Int64(first.timescale)
        for t in presentationTimes where Int64(t.timescale) != scale {
            let g = Int64(SampleTime.gcd(UInt64(scale), UInt64(t.timescale)))
            let (p, o) = (scale / g).multipliedReportingOverflow(by: Int64(t.timescale))
            guard !o, p <= Int64(Int32.max) else { throw TimelineError.incompatibleTimescales }
            scale = p
        }
        var raw: [Int64] = []
        raw.reserveCapacity(presentationTimes.count)
        for t in presentationTimes {
            let (v, o) = t.tick.multipliedReportingOverflow(by: scale / Int64(t.timescale))
            guard !o else { throw TimelineError.overflow }
            raw.append(v)
        }
        raw.sort()
        let origin = raw[0]
        var out: [Int64] = [], duplicates = 0
        out.reserveCapacity(raw.count)
        for v in raw {
            let (d, o) = v.subtractingReportingOverflow(origin)
            guard !o else { throw TimelineError.overflow }
            if let last = out.last, last == d { duplicates += 1 } else { out.append(d) }
        }
        timescale = Int32(scale)
        originTick = origin
        ticks = out
        droppedDuplicates = duplicates
    }

    public func seconds(at index: Int) -> Double { Double(ticks[index]) / Double(timescale) }
}

/// 夹在两个源帧之间的事件时刻。裁剪、导出和慢放都不改写它。
public struct EventAnchor: Sendable, Hashable, Codable {
    public var lowerTick: Int64
    public var upperTick: Int64
    public var fraction: Double
    public var timescale: Int32

    public init(lowerTick: Int64, upperTick: Int64, fraction: Double, timescale: Int32) {
        self.lowerTick = lowerTick
        self.upperTick = upperTick
        self.fraction = fraction
        self.timescale = timescale
    }

    public var seconds: Double {
        (Double(lowerTick) + Double(upperTick - lowerTick) * fraction) / Double(timescale)
    }

    /// 在递增刻度序列里定位某一秒数。超出范围时夹到端点。
    public init(seconds: Double, ticks: [Int64], timescale: Int32) {
        let target = seconds * Double(timescale)
        var lo = 0, hi = max(ticks.count - 1, 0)
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if Double(ticks[mid]) <= target { lo = mid } else { hi = mid - 1 }
        }
        let a = ticks[lo], b = lo + 1 < ticks.count ? ticks[lo + 1] : a
        let f = b > a ? min(max((target - Double(a)) / Double(b - a), 0), 1) : 0
        self.init(lowerTick: a, upperTick: b, fraction: f, timescale: timescale)
    }
}
