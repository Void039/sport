import Foundation
import SportKernel
import SwiftUI
import UIKit

enum Platform {
    /// Apple 芯片 Mac 上只能查看和离线分析。
    static var canCapture: Bool { !ProcessInfo.processInfo.isiOSAppOnMac }
}

enum Format {
    static func speed(_ v: Double?) -> String { v.map { SpeedFormat.text($0) } ?? "—" }
    static func percent(_ v: Double?) -> String { v.map { String(format: "%.0f%%", $0) } ?? "—" }
    static func centimeters(_ m: Double?) -> String { m.map { String(format: "%.1f", $0 * 100) } ?? "—" }
    static func seconds(_ s: Double?, digits: Int = 2) -> String { s.map { String(format: "%.\(digits)f", $0) } ?? "—" }
    static func clock(_ s: Double) -> String {
        let t = max(Int(s.rounded()), 0)
        return String(format: "%d:%02d", t / 60, t % 60)
    }
    static func kilograms(_ kg: Double, _ unit: WeightUnit) -> String {
        String(format: "%.1f %@", Load(kg, .kg).value(in: unit), unit.rawValue)
    }
    static func bytes(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    static func day(_ d: Date) -> String { d.formatted(.dateTime.year().month().day().weekday(.abbreviated)) }

    /// 估值：区间显示为“122–131 kg”，单值直接显示。
    static func estimate(_ e: ProfileEstimate, _ unit: WeightUnit) -> String {
        let a = Load(e.lowKg, .kg).value(in: unit), b = Load(e.highKg, .kg).value(in: unit)
        return e.isRange ? String(format: "%.0f–%.0f %@", a, b, unit.rawValue) : String(format: "%.1f %@", b, unit.rawValue)
    }
    /// 接受逗号或点作小数点。空文本返回 nil。
    static func number(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(t), v.isFinite else { return nil }
        return v
    }
}

extension MovementOrder {
    var title: String {
        switch self {
        case .eccentricFirst: "先下后上"
        case .concentricFirst: "先上后下"
        case .olympic: "奥举（手动记次）"
        }
    }
}

extension TrackingMode {
    var title: String {
        switch self {
        case .none: "不追踪"
        case .barbell: "杠铃"
        case .body: "人体（后续版本）"
        }
    }
}

extension VelocityMetric {
    var title: String { self == .mpv ? "平均推进速度 MPV" : "平均向心速度 MCV" }
}

extension JumpProtocol {
    var title: String {
        switch self {
        case .cmj: "反向纵跳 CMJ"
        case .sj: "蹲跳 SJ"
        case .dj: "跳深 DJ"
        }
    }
    func score(_ v: Double?) -> String {
        guard let v else { return "—" }
        return self == .dj ? String(format: "%.2f m/s", v) : String(format: "%.1f cm", v * 100)
    }
}

extension RepStatus {
    var title: String {
        switch self {
        case .valid: "有效"
        case .needsReview: "待核验"
        case .incomplete: "未完成"
        case .countOnly: "只计次"
        }
    }
    var tint: Color {
        switch self {
        case .valid: .green
        case .needsReview: .orange
        case .incomplete: .red
        case .countOnly: .secondary
        }
    }
}

extension RepExclusion {
    var title: String {
        switch self {
        case .deletedByUser: "已删除"
        case .outsideSet: "不属于本组"
        case .merged: "已并入前一次"
        }
    }
}

/// 所有速度、力量和高度旁边都要有的提示。
struct AccuracyNote: View {
    var body: some View {
        Label("估算值，精度待验证", systemImage: "ruler")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

struct MetricCell: View {
    let title: String
    let value: String
    var unit = ""
    var isMain = false
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(isMain ? .title.weight(.semibold) : .title3.weight(.medium)).monospacedDigit()
                if !unit.isEmpty { Text(unit).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// 数字输入。保留原始文本，避免用 0 冒充未填写。
struct NumberField: View {
    let title: String
    let unit: String
    @Binding var value: Double?
    @State private var text = ""
    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField("未填写", text: $text)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                Text(unit).foregroundStyle(.secondary)
            }
        }
        .onAppear { text = value.map { NumberField.format($0) } ?? "" }
        .onChange(of: text) { value = Format.number(text) }
    }
    static func format(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%g", (v * 1000).rounded() / 1000) }
}

/// 系统分享面板，用来导出 CSV。
struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct AlertMessage: Identifiable {
    let id = UUID()
    var title: String
    var detail: String = ""
}
