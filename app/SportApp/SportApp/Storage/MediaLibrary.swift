import AVFoundation
import Foundation
import SwiftData

/// 应用自己管理的视频目录。只处理这里的副本，不碰相册或文件提供者的源文件。
enum MediaLibrary {
    static var directory: URL {
        let base = URL.applicationSupportDirectory.appending(path: "Media", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }
    static func url(_ fileName: String) -> URL { directory.appending(path: fileName) }
    static func newFileName(_ ext: String = "mov") -> String { UUID().uuidString + "." + ext }

    static func size(_ fileName: String) -> Int64 {
        let v = try? url(fileName).resourceValues(forKeys: [.fileSizeKey])
        return Int64(v?.fileSize ?? 0)
    }
    static func remove(_ fileName: String) { try? FileManager.default.removeItem(at: url(fileName)) }

    static var freeBytes: Int64 {
        let v = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    /// 可播放的文件。数据库说有但磁盘上没有时，据实标为不可用。
    @MainActor
    static func playable(assetID: UUID?, in context: ModelContext) -> (file: LocalMediaFile, url: URL)? {
        guard let assetID else { return nil }
        let q = FetchDescriptor<LocalMediaFile>(predicate: #Predicate { $0.assetID == assetID })
        for f in ((try? context.fetch(q)) ?? []).sorted(by: { $0.createdAt > $1.createdAt }) where f.state == .ready {
            let u = url(f.fileName)
            if FileManager.default.fileExists(atPath: u.path()) { return (f, u) }
            f.state = .unavailable
        }
        return nil
    }

    /// 启动时收拾上次没写完的文件：没有数据库引用的直接删除；写到一半的能打开就保留，打不开标为不可用。
    @MainActor
    static func recover(in context: ModelContext) async {
        let files = (try? context.fetch(FetchDescriptor<LocalMediaFile>())) ?? []
        let known = Set(files.map(\.fileName))
        for f in files where f.state == .writing {
            let ok = (try? await AVURLAsset(url: url(f.fileName)).load(.isPlayable)) ?? false
            f.state = ok ? .ready : .unavailable
            f.byteCount = size(f.fileName)
        }
        let onDisk = (try? FileManager.default.contentsOfDirectory(atPath: directory.path())) ?? []
        for name in onDisk where !known.contains(name) { remove(name) }
        try? context.save()
    }
}
