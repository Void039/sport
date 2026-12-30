import Charts
import SportKernel
import SwiftUI

struct ReviewScreen: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    let recordingID: UUID
    @State private var model: ReviewModel?
    @State private var hasLoaded = false

    var body: some View {
        Group {
            if let model { ReviewContent(model: model) { dismiss() } }
            else if hasLoaded { ContentUnavailableView("找不到这次录制", systemImage: "questionmark.video") }
            else { ProgressView() }
        }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        .task {
            guard !hasLoaded else { return }
            model = ReviewModel(recordingID: recordingID, store: app.store)
            hasLoaded = true
        }
        .onDisappear { model?.playback?.stop() }
    }
}

private struct ReviewContent: View {
    @Bindable var model: ReviewModel
    let onClose: () -> Void
    @AppStorage(PreferenceKey.trimAfterConfirm) private var trimEnabled = true
    @State private var selection: ClosedRange<Double>?
    @State private var isSelecting = false
    @State private var olympicStart: Double?
    @State private var asksConfirm = false
    @State private var isWorking = false
    @State private var alert: AlertMessage?
    @State private var editsSet = false

    private var isOlympic: Bool { model.order == .olympic }

    var body: some View {
        List {
            Section {
                video
                if let p = model.playback { PlaybackControls(playback: p, frame: model.frameDuration) }
                if let n = model.recording.failureNote { Label(n, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange) }
            }
            if model.hasTrace { Section { chart } header: { Text("位移") } footer: { chartFooter } }
            if isOlympic && model.hasTrace { olympicSection }
            if model.isCountOnly {
                Section { Button("加一次", systemImage: "plus") { model.addCountOnly() } } footer: { Text("这段录像没有可信的轨迹，只能记次数，没有速度。") }
            }
            summary
            Section("单次") {
                if model.reps.isEmpty { Text(isOlympic ? "还没有标记动作" : "没有检出动作").foregroundStyle(.secondary) }
                ForEach(Array(model.reps.enumerated()), id: \.element.id) { i, r in
                    RepRow(index: i + 1, rep: r, loss: loss(i), announced: announced(r.id)) { if let t = r.movementStart { model.playback?.seek(to: max(t - 0.3, 0)) } }
                        .swipeActions(edge: .trailing) {
                            if r.exclusion == nil { Button("删除", role: .destructive) { model.setDeleted(true, r.id) } } else { Button("恢复") { model.setDeleted(false, r.id) }.tint(.blue) }
                        }
                        .contextMenu { repMenu(r) }
                }
            }
            Section { AccuracyNote() }
        }
        .navigationTitle(model.set.exercise?.nameSnapshot ?? "回放")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("更多", systemImage: "ellipsis.circle") {
                    Button("撤销上一步", systemImage: "arrow.uturn.backward") { model.undo() }.disabled(!model.canUndo)
                    Button("编辑重量和备注项", systemImage: "square.and.pencil") { editsSet = true }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { confirmBar }
        .sheet(isPresented: $editsSet) { if let e = model.set.exercise { SetLogSheet(exercise: e, set: model.set, unit: model.store.profile.unit) } }
        .alert(item: $alert) { Alert(title: Text($0.title), message: Text($0.detail)) }
        .onChange(of: model.trimWarning) { if let w = model.trimWarning { alert = AlertMessage(title: "视频未裁剪", detail: w) } }
        .confirmationDialog("确认这组", isPresented: $asksConfirm, titleVisibility: .visible) {
            Button("确认") { confirm() }
        } message: { Text(confirmText) }
    }

    // MARK: 画面与曲线

    @ViewBuilder
    private var video: some View {
        if let p = model.playback, let a = model.asset {
            ZStack {
                PlayerSurface(player: p.player)
                TraceOverlay(samples: model.samples, contentSize: a.displaySize, toDisplay: model.display, time: p.time)
            }
            .aspectRatio(CGFloat(a.displaySize.x / max(a.displaySize.y, 1)), contentMode: .fit)
            .frame(maxHeight: 420)
            .frame(maxWidth: .infinity)
            .background(.black)
            .listRowInsets(EdgeInsets())
        } else {
            VStack(alignment: .leading) {
                Text("视频已清理或不可用，轨迹和成绩仍然保留").font(.footnote).foregroundStyle(.secondary)
                if model.hasTrace { TraceFigure(samples: model.samples).frame(height: 240) }
            }
        }
    }

    private var chart: some View {
        Chart {
            ForEach(model.reps.filter { $0.coarseStart != nil && $0.coarseEnd != nil }) { r in
                RectangleMark(xStart: .value("起", r.settlement?.start ?? r.coarseStart!), xEnd: .value("止", r.settlement?.end ?? r.coarseEnd!))
                    .foregroundStyle(r.exclusion == nil ? r.status.tint.opacity(0.22) : Color.gray.opacity(0.15))
            }
            if let s = selection {
                RectangleMark(xStart: .value("起", s.lowerBound), xEnd: .value("止", s.upperBound)).foregroundStyle(.blue.opacity(0.25))
            }
            ForEach(model.curve) { p in
                LineMark(x: .value("秒", p.t), y: .value("米", p.y), series: .value("段", p.segment)).foregroundStyle(.primary).lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            ForEach(model.recording.suspectedBoundaries, id: \.self) { t in
                RuleMark(x: .value("疑似换组", t)).foregroundStyle(.orange).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            }
            if let p = model.playback { RuleMark(x: .value("当前", p.time)).foregroundStyle(.red) }
        }
        .chartXScale(domain: 0...model.duration)
        .chartXAxisLabel("秒")
        .chartYAxisLabel("米")
        .frame(height: 190)
        .chartOverlay { proxy in
            GeometryReader { g in
                if let anchor = proxy.plotFrame {
                    let origin = g[anchor].origin
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: isSelecting ? 0 : 8).onChanged { v in
                            guard let a: Double = proxy.value(atX: v.startLocation.x - origin.x), let b: Double = proxy.value(atX: v.location.x - origin.x) else { return }
                            let lo = min(max(min(a, b), 0), model.duration), hi = min(max(max(a, b), 0), model.duration)
                            if isSelecting { if hi - lo > 0.05 { selection = lo...hi } } else { model.playback?.seek(to: min(max(b, 0), model.duration)) }
                        })
                }
            }
        }
        .accessibilityLabel("整组位移曲线，阴影为已识别的动作")
    }

    @ViewBuilder
    private var chartFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.recording.suspectedBoundaries.isEmpty { Text("橙色虚线处停顿较久，可能换了组。如有误录，请在对应动作上长按，选择“从此处起不属于本组”。") }
            if isOlympic { EmptyView() } else if isSelecting {
                HStack {
                    Text(selection.map { "已选 \(Format.seconds($0.lowerBound))–\(Format.seconds($0.upperBound)) 秒" } ?? "在曲线上拖选漏计的那一次")
                    Spacer()
                    Button("取消") { isSelecting = false; selection = nil }
                    Button("补回") { addSelection() }.disabled(selection == nil)
                }
            } else { Button("补回漏计的一次", systemImage: "plus") { isSelecting = true }.font(.subheadline) }
        }
    }

    private func addSelection() {
        guard let s = selection else { return }
        let n = model.insert(s)
        if n > 0 { alert = AlertMessage(title: "与已有动作重叠", detail: "所选区间和 \(n) 次已有动作重叠。请先删除或合并，再补回。") } else { isSelecting = false; selection = nil }
    }

    private var olympicSection: some View {
        Section {
            HStack {
                Button(olympicStart.map { "起点 \(Format.seconds($0))" } ?? "设为起点") { olympicStart = model.playback?.time }
                Spacer()
                Button("设为终点并记一次") {
                    guard let a = olympicStart, let b = model.playback?.time else { return }
                    if b <= a { alert = AlertMessage(title: "终点要在起点之后") } else if model.insertOlympic(start: a, end: b) > 0 { alert = AlertMessage(title: "与已有动作重叠") } else { olympicStart = nil }
                }
                .disabled(olympicStart == nil || model.playback == nil)
            }
            .buttonStyle(.bordered)
        } header: { Text("手动标记") } footer: { Text("逐帧找到杠铃离地和最高点。只给出峰值速度和行程，不计算 MPV 和估值。") }
    }

    // MARK: 汇总

    private var summary: some View {
        let s = model.summary
        return Section("本组") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    MetricCell(title: "次数", value: "\(s.countedReps)", isMain: true)
                    MetricCell(title: "最快 MPV", value: Format.speed(s.bestMPV), unit: "m/s", isMain: true)
                    MetricCell(title: "最快 MCV", value: Format.speed(s.bestMCV), unit: "m/s", isMain: true)
                }
                GridRow {
                    MetricCell(title: "重量", value: model.set.load.text(in: model.store.profile.unit))
                    MetricCell(title: "末次衰减", value: Format.percent(s.lastVelocityLoss))
                    MetricCell(title: "最大衰减", value: Format.percent(s.maximumVelocityLoss))
                }
            }
            Text("衰减按 \(model.set.velocityLossMetric.rawValue) 计算" + (model.set.targetVelocityLossPct.map { "，提醒阈值 \(Int($0))%" } ?? "")).font(.caption).foregroundStyle(.secondary)
            if s.incompleteReps > 0 { Text("另有 \(s.incompleteReps) 次未完成，不计入次数").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func loss(_ i: Int) -> Double? { let l = model.summary.velocityLosses; return i < l.count ? l[i] : nil }
    private func announced(_ id: UUID) -> String? {
        guard let m = model.set.orderedReps.first(where: { $0.id == id }), let h = m.announcedHundredths, let k = m.announcedMetricRaw else { return nil }
        return "\(k) \(SpeedFormat.text(Double(h) / 100))"
    }

    @ViewBuilder
    private func repMenu(_ r: RepResult) -> some View {
        if r.exclusion == nil {
            if model.previous(of: r.id) != nil && !isOlympic { Button("与上一次合并", systemImage: "arrow.triangle.merge") { model.mergeWithPrevious(r.id) } }
            Button("从此处起不属于本组", systemImage: "scissors") { model.excludeFrom(r.id) }
            Button("删除", systemImage: "trash", role: .destructive) { model.setDeleted(true, r.id) }
        } else { Button("恢复", systemImage: "arrow.uturn.backward") { model.setDeleted(false, r.id) } }
    }

    // MARK: 确认

    private var confirmBar: some View {
        Button { asksConfirm = true } label: {
            HStack { if isWorking { ProgressView() }; Text(isWorking ? "正在保存" : model.set.isConfirmed ? (model.isEdited ? "保存修改" : "已确认") : "确认这组") }.frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(isWorking || (model.set.isConfirmed && !model.isEdited))
        .padding()
        .background(.bar)
    }

    private var confirmText: String {
        var t = model.isEdited ? "会保存你的修改并重算本组、曲线和纪录。原播报值另外保留。" : "确认后计入曲线和纪录。"
        if model.recording.trimStartTick == nil {
            switch model.trimDecision(isEnabled: trimEnabled) {
            case .trim(let a, let b): t += "\n视频只保留 \(Format.seconds(a, digits: 1))–\(Format.seconds(b, digits: 1)) 秒，其余画面会删除。可在“我的”里关闭裁剪。"
            case .keep(let r): t += "\n" + r.explanation + "。"
            }
        }
        return t
    }

    private func confirm() {
        isWorking = true
        Task {
            let decision = model.trimDecision(isEnabled: trimEnabled)
            model.confirm()
            await model.trim(decision)
            isWorking = false
            if model.trimWarning == nil { onClose() }
        }
    }
}

struct RepRow: View {
    let index: Int
    let rep: RepResult
    let loss: Double?
    let announced: String?
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("第 \(index) 次").font(.subheadline.weight(.semibold))
                    Text(rep.exclusion?.title ?? rep.status.title).font(.caption).foregroundStyle(rep.exclusion == nil ? rep.status.tint : .secondary)
                    if rep.isManuallyEdited { Text("人工修订").font(.caption).foregroundStyle(.blue) }
                    Spacer()
                    if let loss { Text("衰减 \(Format.percent(loss))").font(.caption).monospacedDigit() }
                }
                if let s = rep.settlement {
                    HStack {
                        MetricCell(title: "MPV", value: Format.speed(s.mpv))
                        MetricCell(title: "MCV", value: Format.speed(s.mcv))
                        MetricCell(title: "峰值", value: Format.speed(s.pcv))
                        MetricCell(title: "行程 cm", value: Format.centimeters(s.rom))
                        MetricCell(title: "时长 s", value: Format.seconds(s.duration))
                    }
                }
                ForEach(rep.issues, id: \.self) { Text($0.explanation).font(.caption).foregroundStyle(.secondary) }
                if let announced { Text("当时播报 \(announced)").font(.caption2).foregroundStyle(.tertiary) }
            }
            .opacity(rep.exclusion == nil ? 1 : 0.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
