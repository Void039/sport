import SportKernel
import SwiftUI

/// 轨迹叠层：实测为实线，短时预测为虚线，丢失处断开。
struct TraceOverlay: View {
    let samples: [TrackSample]
    let contentSize: Vector2
    /// 编码画面坐标 → 显示画面坐标。
    let toDisplay: (Vector2) -> Vector2
    let time: Double
    /// 只画最近这么多秒。为空时画全部。
    var window: Double? = 2.5

    var body: some View {
        Canvas { context, size in
            guard let m = AspectFitMapping(content: contentSize, container: Vector2(size.width, size.height)) else { return }
            var measured = Path(), predicted = Path(), last: (p: CGPoint, state: TrackingState)?
            for s in visible {
                guard let x = s.pixelX, let y = s.pixelY else { last = nil; continue }
                let q = m.toView(toDisplay(Vector2(x, y))), p = CGPoint(x: q.x, y: q.y)
                if let l = last {
                    if s.state.isTrusted && l.state.isTrusted { measured.move(to: l.p); measured.addLine(to: p) } else { predicted.move(to: l.p); predicted.addLine(to: p) }
                }
                last = (p, s.state)
            }
            context.stroke(measured, with: .color(.green), lineWidth: 3)
            context.stroke(predicted, with: .color(.orange), style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
            if let l = last {
                context.fill(Path(ellipseIn: CGRect(x: l.p.x - 5, y: l.p.y - 5, width: 10, height: 10)), with: .color(l.state.isTrusted ? .green : .orange))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var visible: ArraySlice<TrackSample> {
        guard let window else { return samples[...] }
        let a = lowerBound(time - window), b = lowerBound(time + 0.001)
        return samples[a..<max(a, b)]
    }
    private func lowerBound(_ t: Double) -> Int {
        var lo = 0, hi = samples.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if samples[mid].time.seconds < t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

/// 视频已清理时单独显示的轨迹图，按米等比绘制。
struct TraceFigure: View {
    let samples: [TrackSample]
    var body: some View {
        Canvas { context, size in
            let points = samples.compactMap { s -> Vector2? in s.state.isTrusted ? s.x.flatMap { x in s.y.map { Vector2(x, $0) } } : nil }
            guard let x0 = points.map(\.x).min(), let x1 = points.map(\.x).max(), let y0 = points.map(\.y).min(), let y1 = points.map(\.y).max(), y1 > y0 else { return }
            let scale = min((size.width - 24) / max(x1 - x0, 0.2), (size.height - 24) / (y1 - y0))
            var path = Path()
            for (i, p) in points.enumerated() {
                let q = CGPoint(x: size.width / 2 + (p.x - (x0 + x1) / 2) * scale, y: size.height / 2 - (p.y - (y0 + y1) / 2) * scale)
                if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
            }
            context.stroke(path, with: .color(.green), lineWidth: 2)
        }
        .accessibilityLabel("杠铃轨迹图")
    }
}
