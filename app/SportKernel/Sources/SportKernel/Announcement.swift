import Foundation

/// 播报与界面共用的舍入规则：四舍五入到 0.01 m/s。
public enum SpeedFormat {
    public static func hundredths(_ v: Double) -> Int { Int((v * 100).rounded(.toNearestOrAwayFromZero)) }
    public static func text(_ v: Double) -> String {
        let h = hundredths(v), a = abs(h)
        return (h < 0 ? "-" : "") + "\(a / 100)." + (a % 100 < 10 ? "0" : "") + "\(a % 100)"
    }
}

/// 预解码的语音片段。应用层把每个片段对应到一段缓存好的音频。
public enum VoiceToken: Hashable, Sendable, Codable {
    case digit(Int)
    case point
    /// “均速”，MPV 不确定而改报 MCV 时使用。
    case meanPrefix
    case stopSet
    case lockLost
    case askEndSet
    case recordingStopped
}

public struct Announcement: Sendable, Equatable, Codable {
    public var metric: VelocityMetric
    /// 实际播报的舍入值，单位 0.01 m/s。
    public var hundredths: Int
    public var tokens: [VoiceToken]
    public var isSubstitute: Bool
    public var spokenText: String { SpeedFormat.text(Double(hundredths) / 100) }

    /// 选定口径缺失时：MPV 不确定改报 MCV 并加口径提示；两者都没有则不报。
    public init?(preferred: VelocityMetric, mcv: Double?, mpv: Double?) {
        let substitute = preferred == .mpv && mpv == nil
        guard let v = substitute ? mcv : (preferred == .mpv ? mpv : mcv) else { return nil }
        metric = substitute ? .mcv : preferred
        isSubstitute = substitute
        hundredths = SpeedFormat.hundredths(v)
        tokens = (substitute ? [.meanPrefix] : []) + Announcement.number(hundredths)
    }

    static func number(_ h: Int) -> [VoiceToken] {
        let whole = String(h / 100).compactMap(\.wholeNumberValue)
        return whole.map { .digit($0) } + [.point, .digit(h % 100 / 10), .digit(h % 10)]
    }
}
