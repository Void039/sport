import CoreTransferable
import Foundation
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// 把选中的视频复制进应用目录。优先取相册里未经编辑的原片。
enum VideoImporter {
    struct Picked: Sendable {
        var fileName: String
        var note: String?
    }

    /// 从相册导入。能拿到相册权限时直接读取原始资源，慢动作不会被重新定时。
    static func fromPhotos(_ item: PhotosPickerItem, progress: @escaping @Sendable (Double) -> Void) async throws -> Picked {
        if let id = item.itemIdentifier, await isLibraryReadable(), let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject {
            let resources = PHAssetResource.assetResources(for: asset)
            // .video 是拍摄原件，.fullSizeVideo 是编辑后的成片。
            if let original = resources.first(where: { $0.type == .video }) {
                let ext = (original.originalFilename as NSString).pathExtension
                let name = MediaLibrary.newFileName(ext.isEmpty ? "mov" : ext.lowercased())
                let options = PHAssetResourceRequestOptions()
                options.isNetworkAccessAllowed = true
                options.progressHandler = { progress($0) }
                do { try await PHAssetResourceManager.default().writeData(for: original, toFile: MediaLibrary.url(name), options: options) } catch {
                    MediaLibrary.remove(name)
                    throw error
                }
                let edited = resources.contains { $0.type == .fullSizeVideo || $0.type == .adjustmentData }
                return Picked(fileName: name, note: edited ? "已使用未编辑的原片，相册里的剪辑和变速不生效" : nil)
            }
        }
        guard let movie = try await item.loadTransferable(type: MovieFile.self) else { throw VideoError.unreadable("相册没有返回视频文件") }
        return Picked(fileName: movie.fileName, note: "未取得相册读取权限，拿到的可能是导出版本。跳跃测试建议允许访问后重新导入")
    }

    static func fromFile(_ url: URL) throws -> Picked {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = MediaLibrary.newFileName(url.pathExtension.isEmpty ? "mov" : url.pathExtension.lowercased())
        try FileManager.default.copyItem(at: url, to: MediaLibrary.url(name))
        return Picked(fileName: name, note: nil)
    }

    private static func isLibraryReadable() async -> Bool {
        var s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if s == .notDetermined { s = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        return s == .authorized || s == .limited
    }
}

struct MovieFile: Transferable {
    let fileName: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile(MediaLibrary.url($0.fileName)) } importing: { received in
            let name = MediaLibrary.newFileName(received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension.lowercased())
            try FileManager.default.copyItem(at: received.file, to: MediaLibrary.url(name))
            return MovieFile(fileName: name)
        }
    }
}

/// 全局的“导入视频”按钮。
struct ImportVideoButton<Label: View>: View {
    let onPicked: (VideoImporter.Picked) -> Void
    @ViewBuilder var label: () -> Label
    @State private var showsPhotos = false
    @State private var showsFiles = false
    @State private var selection: PhotosPickerItem?
    @State private var progress: Double?
    @State private var alert: AlertMessage?

    var body: some View {
        Menu {
            Button("从相册选择", systemImage: "photo.on.rectangle") { showsPhotos = true }
            Button("从文件选择", systemImage: "folder") { showsFiles = true }
        } label: {
            if progress != nil { ProgressView() } else { label() }
        }
        .disabled(progress != nil)
        .photosPicker(isPresented: $showsPhotos, selection: $selection, matching: .videos, preferredItemEncoding: .current, photoLibrary: .shared())
        .fileImporter(isPresented: $showsFiles, allowedContentTypes: [.movie]) { result in
            switch result {
            case .success(let url): run { try VideoImporter.fromFile(url) }
            case .failure(let e): alert = AlertMessage(title: "导入失败", detail: e.localizedDescription)
            }
        }
        .onChange(of: selection) {
            guard let item = selection else { return }
            selection = nil
            run { try await VideoImporter.fromPhotos(item) { p in Task { @MainActor in progress = p } } }
        }
        .alert(item: $alert) { Alert(title: Text($0.title), message: Text($0.detail)) }
    }

    private func run(_ work: @escaping () async throws -> VideoImporter.Picked) {
        progress = 0
        Task {
            do { onPicked(try await work()) } catch { alert = AlertMessage(title: "导入失败", detail: "\(error.localizedDescription)\n视频若在 iCloud 中，请联网后重试。") }
            progress = nil
        }
    }
}
