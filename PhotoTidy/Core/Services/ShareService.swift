import SwiftUI
import UIKit
import Photos
import UniformTypeIdentifiers
import AVFoundation

/// 待分享的本地媒体负载（包含临时导出的高清图片/视频 URL，分享完成后自动清理）。
struct SharePayload: Identifiable {
    let id = UUID()
    let items: [Any]
    let tempDirectory: URL?

    func cleanup() {
        if let dir = tempDirectory {
            try? FileManager.default.removeItem(at: dir)
        }
    }
}

/// 系统分享面板（UIActivityViewController）。
struct ShareSheet: UIViewControllerRepresentable {
    let payload: SharePayload
    var onComplete: (() -> Void)?

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: payload.items, applicationActivities: nil)
        vc.completionWithItemsHandler = { _, _, _, _ in
            payload.cleanup()
            onComplete?()
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - PhotoLibraryService 导出分享文件

extension PhotoLibraryService {

    /// 将选中的 PHAsset（照片或视频）导出为可分享的原始文件 URL / UIImage。
    func prepareSharePayload(for items: [PhotoItem]) async -> SharePayload? {
        guard !items.isEmpty else { return nil }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoTidyShare-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        var shareObjects: [Any] = []
        for (idx, item) in items.enumerated() {
            if item.mediaType == .video {
                if let url = await exportVideoURL(for: item.asset, index: idx, in: tempDir) {
                    shareObjects.append(url)
                }
            } else {
                if let obj = await exportImageItem(for: item.asset, index: idx, in: tempDir) {
                    shareObjects.append(obj)
                }
            }
        }

        guard !shareObjects.isEmpty else {
            try? FileManager.default.removeItem(at: tempDir)
            return nil
        }
        return SharePayload(items: shareObjects, tempDirectory: tempDir)
    }

    private func exportImageItem(for asset: PHAsset, index: Int, in dir: URL) async -> Any? {
        let dataResult: (Data?, String?) = await withCheckedContinuation { cont in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.isSynchronous = false
            options.version = .current
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, dataUTI, _, _ in
                cont.resume(returning: (data, dataUTI))
            }
        }

        if let data = dataResult.0, !data.isEmpty {
            let ext = dataResult.1.flatMap { UTType($0)?.preferredFilenameExtension } ?? "jpg"
            let url = dir.appendingPathComponent("photo_\(index + 1).\(ext)")
            if (try? data.write(to: url, options: .atomic)) != nil {
                return url
            }
        }

        // 兜底导出为 UIImage
        return await withCheckedContinuation { cont in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            options.isSynchronous = false
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: PHImageManagerMaximumSize,
                contentMode: .aspectFit,
                options: options
            ) { image, _ in
                cont.resume(returning: image)
            }
        }
    }

    private func exportVideoURL(for asset: PHAsset, index: Int, in dir: URL) async -> URL? {
        let resources = PHAssetResource.assetResources(for: asset)
        let preferred = resources.first(where: { $0.type == .fullSizeVideo })
            ?? resources.first(where: { $0.type == .video })
            ?? resources.first

        if let resource = preferred {
            let rawName = resource.originalFilename.isEmpty ? "video_\(index + 1).mov" : resource.originalFilename
            let destURL = dir.appendingPathComponent("\(index + 1)_\(rawName)")
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true

            let ok: Bool = await withCheckedContinuation { cont in
                PHAssetResourceManager.default().writeData(
                    for: resource,
                    toFile: destURL,
                    options: options
                ) { error in
                    cont.resume(returning: error == nil)
                }
            }
            if ok && FileManager.default.fileExists(atPath: destURL.path) {
                return destURL
            }
        }

        // 兜底通过 requestAVAsset 获取 URL
        if let urlAsset = await requestAVAsset(for: asset) as? AVURLAsset {
            let ext = urlAsset.url.pathExtension.isEmpty ? "mov" : urlAsset.url.pathExtension
            let destURL = dir.appendingPathComponent("video_\(index + 1).\(ext)")
            try? FileManager.default.removeItem(at: destURL)
            if (try? FileManager.default.copyItem(at: urlAsset.url, to: destURL)) != nil {
                return destURL
            }
            return urlAsset.url
        }
        return nil
    }
}
