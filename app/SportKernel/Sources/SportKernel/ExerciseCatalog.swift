import Foundation

public enum TrackingMode: String, Sendable, Codable, CaseIterable { case none, barbell, body }

public struct ReferenceMVT: Sendable, Codable, Equatable {
    public struct Source: Sendable, Codable, Equatable {
        public var note: String
        public var url: String
        public init(note: String, url: String) { self.note = note; self.url = url }
    }
    /// 区间下端与上端（m/s），单一数值时相等。
    public var low: Double
    public var high: Double
    public var sources: [Source]
    public var limitation: String

    public init(low: Double, high: Double, sources: [Source], limitation: String) {
        self.low = low
        self.high = high
        self.sources = sources
        self.limitation = limitation
    }
    public var isRange: Bool { high > low }
}

public struct ExerciseDefinition: Sendable, Codable, Equatable, Identifiable {
    /// 稳定目录 ID，用于跨设备识别内置动作。
    public var id: String
    public var name: String
    public var aliases: [String]
    public var order: MovementOrder
    public var tracking: TrackingMode
    public var minimumROM: Double
    public var slopeRange: ClosedRange<Double>
    public var referenceMCV: ReferenceMVT?
    public var referenceMPV: ReferenceMVT?
    /// 没有参考值时给用户看的说明。
    public var referenceNote: String?
    public var isCustom: Bool

    public init(id: String, name: String, aliases: [String] = [], order: MovementOrder, tracking: TrackingMode = .barbell,
                minimumROM: Double = 0.15, slopeRange: ClosedRange<Double> = ExerciseCatalog.defaultSlopeRange,
                referenceMCV: ReferenceMVT? = nil, referenceMPV: ReferenceMVT? = nil, referenceNote: String? = nil, isCustom: Bool = false) {
        self.id = id
        self.name = name
        self.aliases = aliases
        self.order = order
        self.tracking = tracking
        self.minimumROM = minimumROM
        self.slopeRange = slopeRange
        self.referenceMCV = referenceMCV
        self.referenceMPV = referenceMPV
        self.referenceNote = referenceNote
        self.isCustom = isCustom
    }

    public func reference(_ metric: VelocityMetric) -> ReferenceMVT? { metric == .mcv ? referenceMCV : referenceMPV }
}

/// 首版 15 个内置动作（技术规范 §2.1 第 5 节的动作表）。
public enum ExerciseCatalog {
    public static let version = "catalog-1.7.0"
    public static let defaultSlopeRange: ClosedRange<Double> = -0.025 ... -0.002

    private static func both(_ low: Double, _ high: Double, _ limitation: String, _ sources: [(String, String)]) -> ReferenceMVT {
        ReferenceMVT(low: low, high: high, sources: sources.map { .init(note: $0.0, url: $0.1) }, limitation: limitation)
    }

    private static let squat = both(0.24, 0.32, "样本以男性为主，深度与器械不一", [
        ("自由重量全蹲，0.24±0.06", "https://ro.ecu.edu.au/ecuworkspost2013/3110"),
        ("自由重量半蹲，25 名男性，0.30±0.03", "https://pmc.ncbi.nlm.nih.gov/articles/PMC9806758/"),
        ("史密斯架全蹲，80 名男性，0.32±0.03", "https://pmc.ncbi.nlm.nih.gov/articles/PMC6226068")])
    private static let bench = both(0.17, 0.17, "数据来自史密斯架，自由重量待核对", [
        ("史密斯架研究建议的通用值", "https://digibug.ugr.es/rdf/handle/10481/100441"),
        ("另一项研究，0.16±0.04", "https://www.thieme-connect.de/products/ejournals/pdf/10.1055/s-0030-1248333.pdf")])
    private static let deadlift = both(0.24, 0.33, "两项研究差异较大，其中一项未写明站姿", [
        ("20 名男性，0.24±0.03", "https://www.pubmed.gov/32552373/"),
        ("自由重量，50 人，0.33±0.04", "https://pmc.ncbi.nlm.nih.gov/articles/PMC7429441")])
    private static let press = both(0.19, 0.19, "数据来自史密斯架坐姿", [
        ("史密斯架坐姿，48 名男性，0.19±0.03", "https://pmc.ncbi.nlm.nih.gov/articles/PMC8139344")])
    private static func benchPull(_ v: Double) -> ReferenceMVT {
        both(v, v, "样本只有 18 名男性", [("自由重量，18 名男性，线性模型，±0.04", "https://pmc.ncbi.nlm.nih.gov/articles/PMC6392250")])
    }

    public static let builtIn: [ExerciseDefinition] = [
        .init(id: "back-squat", name: "颈后深蹲", aliases: ["深蹲"], order: .eccentricFirst, referenceMCV: squat, referenceMPV: squat),
        .init(id: "front-squat", name: "前蹲", order: .eccentricFirst, referenceNote: "没有可用的文献数值，不能借用颈后深蹲的数值"),
        .init(id: "bench-press", name: "平板卧推", aliases: ["卧推"], order: .eccentricFirst, referenceMCV: bench, referenceMPV: bench),
        .init(id: "incline-bench-press", name: "上斜卧推", order: .eccentricFirst),
        .init(id: "close-grip-bench-press", name: "窄握卧推", order: .eccentricFirst),
        .init(id: "deadlift", name: "传统硬拉", aliases: ["硬拉"], order: .concentricFirst, referenceMCV: deadlift, referenceMPV: deadlift),
        .init(id: "sumo-deadlift", name: "相扑硬拉", order: .concentricFirst),
        .init(id: "romanian-deadlift", name: "罗马尼亚硬拉", order: .eccentricFirst),
        .init(id: "standing-press", name: "站姿推举", aliases: ["推举"], order: .concentricFirst, referenceNote: "没有可用的文献数值，不能借用坐姿推举的数值"),
        .init(id: "seated-press", name: "坐姿推举", order: .eccentricFirst, referenceMCV: press, referenceMPV: press),
        .init(id: "bent-over-row", name: "俯身划船", aliases: ["划船"], order: .concentricFirst, referenceNote: "没有可用的文献数值，不能借用俯卧划船的数值"),
        .init(id: "bench-pull", name: "俯卧划船", order: .concentricFirst, referenceMCV: benchPull(0.46), referenceMPV: benchPull(0.47)),
        .init(id: "hip-thrust", name: "臀推", order: .concentricFirst, referenceNote: "文献为 0.25±0.03，但摘要未写明速度口径，核对全文前不启用"),
        .init(id: "power-clean", name: "高翻", order: .olympic, referenceNote: "奥举动作不估算 e1RM"),
        .init(id: "snatch", name: "抓举", order: .olympic, referenceNote: "奥举动作不估算 e1RM")
    ]

    public static func definition(id: String) -> ExerciseDefinition? { builtIn.first { $0.id == id } }
}
