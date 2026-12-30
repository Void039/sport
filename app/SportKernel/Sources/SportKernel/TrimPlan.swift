import Foundation

public enum TrimDecision: Sendable, Equatable {
    case keep(Reason)
    /// 保留区间，单位秒，已夹到原片范围。
    case trim(start: Double, end: Double)

    public enum Reason: String, Sendable, Codable {
        case notConfirmed, importedOriginal, notBarbellVideo, noReps, unresolvedReps, lowQuality, sharedAsset, disabledByUser, nothingToGain
        public var explanation: String {
            switch self {
            case .notConfirmed: "尚未确认，保留完整视频"
            case .importedOriginal: "导入的原片不裁剪"
            case .notBarbellVideo: "只有杠铃录像会裁剪"
            case .noReps: "没有检出动作，保留完整视频"
            case .unresolvedReps: "还有动作待核验，保留完整视频"
            case .lowQuality: "首尾动作质量不足，保留完整视频"
            case .sharedAsset: "视频被其他记录引用，不裁剪"
            case .disabledByUser: "已选择保留完整视频"
            case .nothingToGain: "首尾没有多余画面"
            }
        }
    }
}

public enum TrimPlanner {
    public static let margin = 1.5

    public static func decide(isConfirmed: Bool, isImported: Bool, isBarbell: Bool, isShared: Bool, isEnabled: Bool,
                              duration: Double, reps: [RepResult]) -> TrimDecision {
        if !isConfirmed { return .keep(.notConfirmed) }
        if isImported { return .keep(.importedOriginal) }
        if !isBarbell { return .keep(.notBarbellVideo) }
        if isShared { return .keep(.sharedAsset) }
        if !isEnabled { return .keep(.disabledByUser) }
        // 误录到组外的动作不影响保留范围，但其余动作都必须有完整边界。
        let counted = reps.filter { $0.exclusion == nil }
        if counted.isEmpty { return .keep(.noReps) }
        if counted.contains(where: { $0.movementStart == nil || $0.coarseEnd == nil }) { return .keep(.unresolvedReps) }
        guard let first = counted.min(by: { $0.movementStart! < $1.movementStart! }), let last = counted.max(by: { $0.coarseEnd! < $1.coarseEnd! }) else { return .keep(.noReps) }
        if first.status != .valid || last.status != .valid { return .keep(.lowQuality) }
        let a = max(0, first.movementStart! - margin), b = min(duration, max(last.coarseEnd!, last.settlement?.end ?? 0) + margin)
        return a <= 0.05 && b >= duration - 0.05 ? .keep(.nothingToGain) : .trim(start: a, end: b)
    }
}
