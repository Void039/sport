import Foundation

/// 只影响本机行为的开关，放在 UserDefaults。训练数据一律进数据库。
enum PreferenceKey {
    static let announceSpeed = "announceSpeed"
    static let trimAfterConfirm = "trimAfterConfirm"
    static let recordingFrameRate = "recordingFrameRate"
    static let restSeconds = "restSeconds"
    static let lastCircle = "lastCircle"
    static let deviceID = "deviceID"

    static func register() {
        UserDefaults.standard.register(defaults: [announceSpeed: true, trimAfterConfirm: true, recordingFrameRate: 60, restSeconds: 150])
        if UserDefaults.standard.string(forKey: deviceID) == nil { UserDefaults.standard.set(UUID().uuidString, forKey: deviceID) }
    }
    static var currentDevice: String { UserDefaults.standard.string(forKey: deviceID) ?? "" }
}
