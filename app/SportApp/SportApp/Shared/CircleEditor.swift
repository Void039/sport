import SportKernel
import SwiftUI

/// 在画面上放置并调整杠铃片外圆。坐标为画面像素，与手机显示大小无关。
struct CircleEditor: View {
    @Binding var circle: PlateOutline?
    let contentSize: Vector2
    var isSnapped = false
    @State private var dragStart: PlateOutline?

    var body: some View {
        GeometryReader { g in
            if let m = AspectFitMapping(content: contentSize, container: Vector2(g.size.width, g.size.height)) {
                ZStack {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .local) { place($0, m) }
                    if let c = circle { editor(c, m) }
                }
            }
        }
        .accessibilityLabel("在杠铃片外缘画圈")
    }

    private func place(_ p: CGPoint, _ m: AspectFitMapping) {
        let q = m.toContent(Vector2(p.x, p.y))
        guard q.x >= 0, q.y >= 0, q.x <= contentSize.x, q.y <= contentSize.y else { return }
        circle = PlateOutline(cx: q.x, cy: q.y, radius: circle?.radius ?? min(contentSize.x, contentSize.y) * 0.18)
    }

    private func editor(_ c: PlateOutline, _ m: AspectFitMapping) -> some View {
        let center = m.toView(Vector2(c.cx, c.cy)), r = m.toView(length: c.radius)
        return ZStack {
            Circle()
                .stroke(isSnapped ? Color.green : Color.yellow, style: StrokeStyle(lineWidth: 2.5, dash: isSnapped ? [] : [8, 5]))
                .contentShape(Circle())
                .frame(width: 2 * r, height: 2 * r)
                .position(x: center.x, y: center.y)
                .gesture(move(c, m))
            // 右侧手柄调整半径。
            Circle()
                .fill(.white)
                .overlay(Image(systemName: "arrow.left.and.right").font(.caption2.bold()).foregroundStyle(.black))
                .frame(width: 30, height: 30)
                .padding(9)
                .contentShape(Rectangle())
                .position(x: center.x + r, y: center.y)
                .gesture(resize(c, m))
                .accessibilityLabel("调整圆的大小")
        }
    }

    private func move(_ c: PlateOutline, _ m: AspectFitMapping) -> some Gesture {
        DragGesture()
            .onChanged { v in
                let s = dragStart ?? c
                dragStart = s
                circle = PlateOutline(cx: min(max(s.cx + m.toContent(length: v.translation.width), 0), contentSize.x),
                                      cy: min(max(s.cy + m.toContent(length: v.translation.height), 0), contentSize.y), radius: s.radius)
            }
            .onEnded { _ in dragStart = nil }
    }

    private func resize(_ c: PlateOutline, _ m: AspectFitMapping) -> some Gesture {
        DragGesture()
            .onChanged { v in
                let s = dragStart ?? c
                dragStart = s
                let r = s.radius + m.toContent(length: v.translation.width)
                circle = PlateOutline(cx: s.cx, cy: s.cy, radius: min(max(r, 20), min(contentSize.x, contentSize.y) * 0.6))
            }
            .onEnded { _ in dragStart = nil }
    }
}
