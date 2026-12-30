import Foundation

public enum WeightUnit: String, Sendable, Codable, CaseIterable {
    case kg, lb
    public var gramsPerUnit: Double { self == .kg ? 1000 : 453.59237 }
}

/// 重量键为整数克。切换显示单位不改变它。
public struct Load: Sendable, Hashable, Codable, Comparable {
    public var grams: Int
    public init(grams: Int) { self.grams = grams }
    public init(_ value: Double, _ unit: WeightUnit) { grams = Int((value * unit.gramsPerUnit).rounded(.toNearestOrAwayFromZero)) }
    public var kilograms: Double { Double(grams) / 1000 }
    public func value(in unit: WeightUnit) -> Double { Double(grams) / unit.gramsPerUnit }
    public static func < (a: Load, b: Load) -> Bool { a.grams < b.grams }

    public func text(in unit: WeightUnit) -> String {
        let v = (value(in: unit) * 100).rounded() / 100
        if v == v.rounded() { return "\(Int(v)) \(unit.rawValue)" }
        var s = String(format: "%.2f", v)
        while s.hasSuffix("0") { s.removeLast() }
        return "\(s) \(unit.rawValue)"
    }
}
