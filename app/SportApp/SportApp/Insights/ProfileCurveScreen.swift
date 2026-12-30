import Charts
import SportKernel
import SwiftData
import SwiftUI

/// 负荷速度曲线：某次训练的数据点、拟合线和估值。
struct ProfileCurveScreen: View {
    @Environment(AppEnvironment.self) private var app
    let exercise: ExerciseRecord
    @State private var metric = VelocityMetric.mpv
    @State private var selected: UUID?
    @Query(sort: \LoadVelocityRecord.computedAt, order: .reverse) private var all: [LoadVelocityRecord]

    private var records: [LoadVelocityRecord] {
        all.filter { $0.exerciseKey == exercise.exerciseKey && $0.metricRaw == metric.rawValue && $0.session?.isTombstoned == false }
            .sorted { ($0.session?.startedAt ?? .distantPast) > ($1.session?.startedAt ?? .distantPast) }
    }

    var body: some View {
        let unit = app.store.profile.unit, current = records.first { $0.id == selected } ?? records.first
        List {
            Picker("口径", selection: $metric) { ForEach(VelocityMetric.allCases.reversed(), id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            if let current, let r = current.result {
                Section {
                    estimate(r, unit)
                    curve(r, unit).frame(height: 260)
                } header: { Text(current.session.map { Format.day($0.startedAt) } ?? "") }
                Section("拟合") {
                    LabeledContent("数据点", value: "\(r.points.count) 个重量")
                    if let s = r.spanKg { LabeledContent("重量跨度", value: Format.kilograms(s, unit)) }
                    if let l = r.line { LabeledContent("拟合优度 R²", value: String(format: "%.3f", l.r2)) }
                    if let e = r.estimate { LabeledContent("所用最低速度", value: mvt(e.mvt)) }
                    if r.suggestsLighterLoad { Text("最轻的重量仍偏重，下次加一组更轻的可以提高可靠性").font(.footnote).foregroundStyle(.secondary) }
                }
                if !r.excluded.isEmpty {
                    Section("没有用到的组") {
                        ForEach(Array(r.excluded.enumerated()), id: \.offset) { _, x in LabeledContent(load(of: x.setID, in: current)?.text(in: unit) ?? "—", value: x.reason.explanation) }
                    }
                }
            } else {
                ContentUnavailableView("还没有曲线", systemImage: "chart.xyaxis.line", description: Text("同一次训练里用至少 3 个不同重量录制并确认后生成。重量跨度需达到 15 kg 或最重负荷的 20%。"))
            }
            if records.count > 1 {
                Section("历史") {
                    ForEach(records) { r in
                        Button { selected = r.id } label: {
                            LabeledContent(r.session.map { Format.day($0.startedAt) } ?? "", value: r.result?.estimate.map { Format.estimate($0, unit) + ($0.grade == .reference ? "（参考）" : "") } ?? "未出估值")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Section { AccuracyNote() }
        }
        .navigationTitle(exercise.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func estimate(_ r: LoadVelocityResult, _ unit: WeightUnit) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let e = r.estimate {
                Text(e.grade == .formal ? "估算 1RM" : "参考估值").font(.caption).foregroundStyle(.secondary)
                Text(Format.estimate(e, unit)).font(.largeTitle.weight(.semibold)).monospacedDigit()
                Text(e.grade == .formal ? "按你自己的最低速度计算" : "参考估值不刷新纪录。在两个不同训练日测得个人最低速度后，才算正式估值。").font(.footnote).foregroundStyle(.secondary)
                if e.isLowClipped { Text("下限已按本次完成的最大重量修正").font(.footnote).foregroundStyle(.secondary) }
            } else {
                Text("这次不出估值").font(.headline)
                if let why = r.rejection { Text(why.explanation).font(.footnote).foregroundStyle(.secondary) }
                if let last = app.store.latestEstimate(exerciseKey: exercise.exerciseKey, metric: metric) {
                    Text("上次有效结果：\(Format.estimate(last.estimate, unit))\(last.estimate.grade == .reference ? "（参考）" : "")，\(Format.day(last.date))").font(.footnote)
                }
            }
        }
    }

    private func curve(_ r: LoadVelocityResult, _ unit: WeightUnit) -> some View {
        let maximum = max(r.points.map(\.load.kilograms).max() ?? 0, r.estimate?.highKg ?? 0), minimum = r.points.map(\.load.kilograms).min() ?? 0
        func x(_ kg: Double) -> Double { Load(kg, .kg).value(in: unit) }
        return Chart {
            if let l = r.line {
                LineMark(x: .value("重量", x(minimum)), y: .value("速度", l.velocity(at: minimum)), series: .value("线", "拟合")).foregroundStyle(.blue)
                LineMark(x: .value("重量", x(maximum)), y: .value("速度", l.velocity(at: maximum)), series: .value("线", "拟合")).foregroundStyle(.blue)
            }
            ForEach(r.points, id: \.repID) { p in PointMark(x: .value("重量", x(p.load.kilograms)), y: .value("速度", p.velocity)).foregroundStyle(.blue) }
            if let e = r.estimate {
                if e.mvt.high > e.mvt.low {
                    RectangleMark(yStart: .value("下", e.mvt.low), yEnd: .value("上", e.mvt.high)).foregroundStyle(.orange.opacity(0.18))
                } else { RuleMark(y: .value("最低速度", e.mvt.low)).foregroundStyle(.orange).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3])) }
            }
        }
        .chartXAxisLabel(unit.rawValue)
        .chartYAxisLabel("\(r.metric.rawValue) m/s")
        .chartYScale(domain: .automatic(includesZero: true))
        .chartXScale(domain: .automatic(includesZero: false))
        .accessibilityLabel("负荷速度曲线，\(r.points.count) 个数据点")
    }

    private func mvt(_ m: MVTInput) -> String {
        let v = m.high > m.low ? "\(Format.speed(m.low))–\(Format.speed(m.high))" : Format.speed(m.low)
        return "\(v) m/s · " + (m.origin == .personal ? "个人 \(m.personalRecordCount) 次" : "文献参考")
    }
    private func load(of id: UUID, in r: LoadVelocityRecord) -> Load? { r.session?.orderedExercises.flatMap(\.orderedSets).first { $0.id == id }?.load }
}
