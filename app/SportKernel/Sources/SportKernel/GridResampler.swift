import Foundation

/// 把可信源样本按源时间插值到整组原点的名义网格，再逐级二倍降采样到 60 Hz。
struct GridResampler: Sendable {
    let tier: FrameRateTier
    let gridHz: Int
    /// 最后一个网格点允许比最后一个源样本晚多少（占源帧周期的比例），只吸收时间戳抖动。
    static let slack = 0.05

    /// 结算窗口的最后一个网格序号：粗终点后满 `tail` 帧的第一个网格点。
    static func lastIndex(coarseEnd: Double, tail: Int, hz: Int) -> Int {
        Int((coarseEnd * Double(hz) + Double(tail) - 1e-9).rounded(.up))
    }

    /// 需要等到的源样本时刻。
    func requiredSampleTime(lastIndex: Int) -> Double {
        Double(lastIndex) / Double(gridHz) - GridResampler.slack / Double(tier.rawValue)
    }

    /// `times` 与 `values` 须属于同一有效段并递增。只使用到第一个满足所需时刻的样本为止，
    /// 因此实时结算与离线重放得到同一结果。
    func window(times: ArraySlice<Double>, values: ArraySlice<Double>, lastIndex: Int) -> GridWindow? {
        guard let first = times.first, times.count >= 2 else { return nil }
        let need = requiredSampleTime(lastIndex: lastIndex)
        guard let cut = times.firstIndex(where: { $0 >= need }) else { return nil }
        let ts = Array(times[times.startIndex...cut]), ys = Array(values[values.startIndex..<(values.startIndex + ts.count)])
        guard ts.count >= 2 else { return nil }
        let ratio = tier.rawValue / gridHz, hz = Double(tier.rawValue)
        // 起点对齐到 60 Hz 网格，保证逐级保留偶数样本时相位不变。
        let firstGrid = Int((first * Double(gridHz) - 1e-9).rounded(.up))
        guard firstGrid <= lastIndex else { return nil }
        var fine: [Double] = [], k = 0
        fine.reserveCapacity((lastIndex - firstGrid) * ratio + 1)
        for m in (firstGrid * ratio)...(lastIndex * ratio) {
            let t = Double(m) / hz
            while k + 2 < ts.count, ts[k + 1] < t { k += 1 }
            let f = (t - ts[k]) / (ts[k + 1] - ts[k])
            fine.append(ys[k] + f * (ys[k + 1] - ys[k]))
        }
        var r = ratio
        while r > 1 { fine = SignalChain.halve(fine); r /= 2 }
        return GridWindow(firstIndex: firstGrid, y: fine, hz: gridHz)
    }
}
