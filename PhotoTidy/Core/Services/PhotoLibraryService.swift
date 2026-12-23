import Foundation
import Photos
import UIKit
import AVFoundation
import ImageIO

/// 系统相簿同步结果。
struct AlbumSyncSummary: Equatable {
    let albumsProcessed: Int
    let photosAdded: Int
    let failedCount: Int
}

/// 照片库访问与写操作（授权、读取、建相簿、同步原生相簿、删除、取图/视频）。
/// 所有写操作都通过 PHPhotoLibrary，删除会进入系统「最近删除」（30 天可恢复）。
final class PhotoLibraryService: NSObject, ObservableObject {
    static let shared = PhotoLibraryService()

    @Published var authorizationStatus: PHAuthorizationStatus
    @Published var allAssets: [PhotoItem] = []
    @Published var hasLoadedOnce = false

    private let imageManager = PHCachingImageManager()
    private let thumbnailCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 450
        cache.totalCostLimit = 90 * 1024 * 1024
        return cache
    }()
    private let assetByteSizeCache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 5000
        return cache
    }()
    private var isRefreshing = false

    override private init() {
        authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        super.init()
        PHPhotoLibrary.shared().register(self)
        if authorizationStatus == .authorized || authorizationStatus == .limited {
            Task { @MainActor in
                await self.refreshAssetsAsync()
            }
        }
    }

    // MARK: - 授权

    func requestAuthorization() async -> PHAuthorizationStatus {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        await MainActor.run { self.authorizationStatus = status }
        if status == .authorized || status == .limited {
            await refreshAssetsAsync()
        }
        return status
    }

    var isAuthorized: Bool {
        authorizationStatus == .authorized || authorizationStatus == .limited
    }

    // MARK: - 读取

    @MainActor
    func refreshAssets() {
        let items = Self.fetchAllPhotoItems()
        applyFetchedItems(items)
    }

    /// 异步从后台线程加载所有照片/视频，避免主线程卡顿并确保立即可见。
    @MainActor
    func refreshAssetsAsync() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let items = await Task.detached(priority: .userInitiated) {
            Self.fetchAllPhotoItems()
        }.value
        applyFetchedItems(items)
    }

    @MainActor
    private func applyFetchedItems(_ items: [PhotoItem]) {
        hasLoadedOnce = true
        if items.count != allAssets.count || items != allAssets {
            allAssets = items
        }
    }

    nonisolated private static func fetchAllPhotoItems() -> [PhotoItem] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(with: options)
        var items: [PhotoItem] = []
        items.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            items.append(PhotoItem(id: asset.localIdentifier, asset: asset))
        }
        return items
    }

    /// 同步读取内存缩略图缓存，避免网格回滚或页面切换时闪白。
    func cachedThumbnail(
        for assetID: String,
        targetSize: CGSize,
        contentMode: PHImageContentMode = .aspectFill
    ) -> UIImage? {
        thumbnailCache.object(forKey: Self.thumbnailCacheKey(assetID: assetID, targetSize: targetSize, contentMode: contentMode))
    }

    /// 异步取缩略图并自动写入内存缓存（命中缓存时同步零开销返回）。
    @discardableResult
    func requestCachedThumbnail(
        for asset: PHAsset,
        targetSize: CGSize,
        contentMode: PHImageContentMode = .aspectFill,
        completion: @escaping @MainActor (UIImage) -> Void
    ) -> PHImageRequestID? {
        let key = Self.thumbnailCacheKey(assetID: asset.localIdentifier, targetSize: targetSize, contentMode: contentMode)
        if let cached = thumbnailCache.object(forKey: key) {
            if Thread.isMainThread {
                MainActor.assumeIsolated { completion(cached) }
            } else {
                DispatchQueue.main.async { completion(cached) }
            }
            return nil
        }

        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false

        let cache = thumbnailCache
        return imageManager.requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: contentMode,
            options: options
        ) { image, info in
            guard let image else { return }
            let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
            if !isDegraded {
                let bytes = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
                cache.setObject(image, forKey: key, cost: max(bytes, 1))
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated { completion(image) }
            } else {
                DispatchQueue.main.async { completion(image) }
            }
        }
    }

    /// 预热即将滑入视口的系统缩略图。
    func preheatThumbnails(for assets: [PHAsset], targetSize: CGSize) {
        guard !assets.isEmpty else { return }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        imageManager.startCachingImages(for: assets, targetSize: targetSize, contentMode: .aspectFill, options: options)
    }

    /// 异步取缩略图 UIImage（返回请求 ID 以支持取消）。
    @discardableResult
    func requestImage(for asset: PHAsset,
                      targetSize: CGSize,
                      contentMode: PHImageContentMode = .aspectFill,
                      fastDelivery: Bool = false,
                      completion: @escaping @Sendable (UIImage?) -> Void) -> PHImageRequestID {
        let options = PHImageRequestOptions()
        options.deliveryMode = fastDelivery ? .opportunistic : .highQualityFormat
        options.resizeMode = fastDelivery ? .fast : .exact
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false
        return imageManager.requestImage(for: asset,
                                  targetSize: targetSize,
                                  contentMode: contentMode,
                                  options: options) { image, _ in
            completion(image)
        }
    }

    private nonisolated static func thumbnailCacheKey(
        assetID: String,
        targetSize: CGSize,
        contentMode: PHImageContentMode
    ) -> NSString {
        "\(assetID)-\(Int(targetSize.width))x\(Int(targetSize.height))-\(contentMode.rawValue)" as NSString
    }

    /// 取消一个挂起的图片请求。
    func cancelImageRequest(_ requestID: PHImageRequestID) {
        imageManager.cancelImageRequest(requestID)
    }

    /// 异步取 CGImage（用于 Vision 分析，返回单次回调结果）。
    func cgImage(for asset: PHAsset, targetSize: CGSize) async -> CGImage? {
        await cgImageWithOrientation(for: asset, targetSize: targetSize)?.0
    }

    /// 异步取 CGImage 与图像朝向（避免竖拍照片传入 Vision 时方向旋转导致人脸检测失败）。
    func cgImageWithOrientation(for asset: PHAsset, targetSize: CGSize) async -> (CGImage, CGImagePropertyOrientation)? {
        let state = LockedContinuationState()
        return await withCheckedContinuation { cont in
            let options = PHImageRequestOptions()
            options.deliveryMode = .fastFormat
            options.isNetworkAccessAllowed = true
            options.isSynchronous = false
            options.resizeMode = .fast

            let reqID = imageManager.requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFit,
                options: options
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                let hasError = info?[PHImageErrorKey] != nil
                if isDegraded && !isCancelled && !hasError && image == nil {
                    return
                }
                if state.tryResume() {
                    if let image, let cg = Self.renderCGImage(image) {
                        cont.resume(returning: (cg, CGImagePropertyOrientation(image.imageOrientation)))
                    } else {
                        cont.resume(returning: nil)
                    }
                }
            }
            state.setRequestID(reqID)

            let manager = imageManager
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3.0) {
                if state.tryResume() {
                    manager.cancelImageRequest(reqID)
                    cont.resume(returning: nil)
                }
            }
        }
    }

    nonisolated private static func renderCGImage(_ image: UIImage) -> CGImage? {
        if let cg = image.cgImage { return cg }
        if let ci = image.ciImage {
            return CIContext(options: nil).createCGImage(ci, from: ci.extent)
        }
        return nil
    }

    /// 异步取视频 AVAsset（带一次性回调锁防止异常双回调崩溃）。
    func requestAVAsset(for asset: PHAsset) async -> AVAsset? {
        await withCheckedContinuation { cont in
            let lock = NSLock()
            var finished = false
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.version = .current
            options.deliveryMode = .automatic
            imageManager.requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                cont.resume(returning: avAsset)
            }
        }
    }

    /// 异步获取可直接交给 AVPlayer 播放的 AVPlayerItem（优先原生 `requestPlayerItem`，失败时回退 `requestAVAsset`）。
    func requestPlayerItem(for asset: PHAsset) async -> AVPlayerItem? {
        let item: AVPlayerItem? = await withCheckedContinuation { cont in
            let lock = NSLock()
            var finished = false
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.version = .current
            options.deliveryMode = .automatic
            imageManager.requestPlayerItem(forVideo: asset, options: options) { playerItem, _ in
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                cont.resume(returning: playerItem)
            }
        }
        if let item { return item }
        guard let avAsset = await requestAVAsset(for: asset) else { return nil }
        return await MainActor.run { AVPlayerItem(asset: avAsset) }
    }

    // MARK: - iOS 原生相簿操作

    /// 统一生成原生相簿名称。
    static func systemAlbumTitle(for group: PhotoGroup) -> String {
        switch group.kind {
        case .location: return "📍 \(group.title)"
        case .people:   return "👤 \(group.title)"
        case .burst:    return "🎞️ \(group.title)"
        case .similar:  return "✨ \(group.title)"
        }
    }

    /// 查找已存在的相簿，找不到则创建。
    @discardableResult
    func findOrCreateAlbum(title: String) async throws -> PHAssetCollection? {
        if let existing = existingAlbumsByTitle()[title] {
            return existing
        }

        var placeholder: PHObjectPlaceholder?
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
            placeholder = req.placeholderForCreatedAssetCollection
        }
        guard let placeholder else { return nil }
        let result = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [placeholder.localIdentifier],
                                                             options: nil)
        return result.firstObject
    }

    /// 把一组资产加入指定相簿（自动去重，仅添加相簿内尚未包含的照片/视频）。
    @discardableResult
    func addAssets(_ ids: [String], to album: PHAssetCollection) async throws -> Int {
        guard !ids.isEmpty else { return 0 }
        let existingIDs = existingAssetIDs(in: album)
        let missingIDs = ids.filter { !existingIDs.contains($0) }
        guard !missingIDs.isEmpty else { return 0 }

        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCollectionChangeRequest(for: album)
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: missingIDs, options: nil)
            req?.addAssets(assets)
        }
        return missingIDs.count
    }

    /// 创建或更新相簿并写入资产。
    @discardableResult
    func saveToAlbum(title: String, assetIDs: [String]) async throws -> Int {
        guard !assetIDs.isEmpty else { return 0 }
        if let existing = existingAlbumsByTitle()[title] {
            return try await addAssets(assetIDs, to: existing)
        }

        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: assetIDs, options: nil)
            req.addAssets(assets)
        }
        return assetIDs.count
    }

    /// 将多个分组一键整理到 iOS 原生「照片」App 的「我的相簿」中（幂等增量同步）。
    func syncGroupsToSystemAlbums(
        _ groups: [PhotoGroup],
        onProgress: @escaping @Sendable (Int, Int, String) -> Void
    ) async -> AlbumSyncSummary {
        let validGroups = groups.filter { !$0.items.isEmpty }
        guard !validGroups.isEmpty else {
            return AlbumSyncSummary(albumsProcessed: 0, photosAdded: 0, failedCount: 0)
        }

        var existingMap = existingAlbumsByTitle()
        var processed = 0
        var totalAdded = 0
        var failed = 0

        for (index, group) in validGroups.enumerated() {
            let title = Self.systemAlbumTitle(for: group)
            onProgress(index, validGroups.count, title)
            let ids = group.items.map(\.id)

            do {
                if let existingAlbum = existingMap[title] {
                    let added = try await addAssets(ids, to: existingAlbum)
                    totalAdded += added
                    processed += 1
                } else {
                    var placeholder: PHObjectPlaceholder?
                    try await PHPhotoLibrary.shared().performChanges {
                        let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
                        req.addAssets(assets)
                        placeholder = req.placeholderForCreatedAssetCollection
                    }
                    if let placeholder,
                       let created = PHAssetCollection.fetchAssetCollections(
                           withLocalIdentifiers: [placeholder.localIdentifier], options: nil
                       ).firstObject {
                        existingMap[title] = created
                    }
                    totalAdded += ids.count
                    processed += 1
                }
            } catch {
                failed += 1
            }
        }

        onProgress(validGroups.count, validGroups.count, "")
        return AlbumSyncSummary(albumsProcessed: processed, photosAdded: totalAdded, failedCount: failed)
    }

    private func existingAlbumsByTitle() -> [String: PHAssetCollection] {
        let existing = PHAssetCollection.fetchAssetCollections(with: .album,
                                                               subtype: .albumRegular,
                                                               options: nil)
        var map: [String: PHAssetCollection] = [:]
        existing.enumerateObjects { collection, _, _ in
            if let title = collection.localizedTitle, !title.isEmpty {
                map[title] = collection
            }
        }
        return map
    }

    private func existingAssetIDs(in album: PHAssetCollection) -> Set<String> {
        let assets = PHAsset.fetchAssets(in: album, options: nil)
        var ids = Set<String>()
        ids.reserveCapacity(assets.count)
        assets.enumerateObjects { asset, _, _ in
            ids.insert(asset.localIdentifier)
        }
        return ids
    }

    // MARK: - 删除 & 存储空间估算

    /// 估算一组资产实际占用的本地存储空间（字节），仅使用系统公开 API 并结合内存缓存减少重复磁盘读取。
    nonisolated func estimateStorageBytes(forIDs ids: [String], preferMetadataOnly: Bool = false) async -> Int64 {
        guard !ids.isEmpty else { return 0 }
        let cache = assetByteSizeCache
        return await Task.detached(priority: .utility) {
            let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            guard fetchResult.count > 0 else { return Int64(0) }
            var assets: [PHAsset] = []
            assets.reserveCapacity(fetchResult.count)
            fetchResult.enumerateObjects { asset, _, _ in
                assets.append(asset)
            }
            return await Self.estimateStorageBytes(for: assets, cache: cache, preferMetadataOnly: preferMetadataOnly)
        }.value
    }

    nonisolated func estimateStorageBytes(for items: [PhotoItem], preferMetadataOnly: Bool = false) async -> Int64 {
        let assets = items.map(\.asset)
        let cache = assetByteSizeCache
        return await Task.detached(priority: .utility) {
            await Self.estimateStorageBytes(for: assets, cache: cache, preferMetadataOnly: preferMetadataOnly)
        }.value
    }

    nonisolated func estimateStorageBytes(for assets: [PHAsset], preferMetadataOnly: Bool = false) async -> Int64 {
        let cache = assetByteSizeCache
        return await Task.detached(priority: .utility) {
            await Self.estimateStorageBytes(for: assets, cache: cache, preferMetadataOnly: preferMetadataOnly)
        }.value
    }

    nonisolated private static func estimateStorageBytes(
        for assets: [PHAsset],
        cache: NSCache<NSString, NSNumber>,
        preferMetadataOnly: Bool
    ) async -> Int64 {
        guard !assets.isEmpty else { return 0 }
        var total: Int64 = 0
        for asset in assets {
            let key = asset.localIdentifier as NSString
            if let cached = cache.object(forKey: key) {
                total += cached.int64Value
                continue
            }
            let size = await estimateAssetByteSize(asset, preferMetadataOnly: preferMetadataOnly)
            if size > 0 {
                cache.setObject(NSNumber(value: size), forKey: key)
            }
            total += size
        }
        return total
    }

    nonisolated private static func estimateAssetByteSize(_ asset: PHAsset, preferMetadataOnly: Bool) async -> Int64 {
        let resources = PHAssetResource.assetResources(for: asset)

        if #available(iOS 27, *) {
            var directSum: Int64 = 0
            var hasAny = false
            for resource in resources {
                if let size = resource.dataSize {
                    directSum += Int64(size)
                    hasAny = true
                }
            }
            if hasAny && directSum > 0 {
                return directSum
            }
        }

        // 视频/音频优先通过 AVURLAsset 读取本地文件分配大小，避免流式读取大视频耗时
        if asset.mediaType == .video || asset.mediaType == .audio {
            if let videoBytes = await localAVAssetFileSize(for: asset), videoBytes > 0 {
                return videoBytes
            }
        }

        // 列表估算模式跳过全文件流式读取，防止打开「待清理」时对数百张大图造成 I/O 阻塞
        if !preferMetadataOnly {
            var resourceSum: Int64 = 0
            for resource in resources where resource.type != .adjustmentBasePhoto {
                resourceSum += await localResourceByteSize(for: resource)
            }
            if resourceSum > 0 {
                return resourceSum
            }
        }

        return heuristicByteSize(for: asset)
    }

    nonisolated private static func localAVAssetFileSize(for asset: PHAsset) async -> Int64? {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .highQualityFormat
        return await withCheckedContinuation { cont in
            let guardState = LockedByteState()
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                guard guardState.tryFinish() else { return }
                if let urlAsset = avAsset as? AVURLAsset,
                   let values = try? urlAsset.url.resourceValues(
                       forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
                   ) {
                    let size = values.totalFileAllocatedSize
                        ?? values.fileAllocatedSize
                        ?? values.fileSize
                        ?? 0
                    cont.resume(returning: size > 0 ? Int64(size) : nil)
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    nonisolated private static func localResourceByteSize(for resource: PHAssetResource) async -> Int64 {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        return await withCheckedContinuation { cont in
            let state = LockedByteState()
            PHAssetResourceManager.default().requestData(
                for: resource,
                options: options,
                dataReceivedHandler: { chunk in
                    state.addBytes(Int64(chunk.count))
                },
                completionHandler: { error in
                    guard state.tryFinish() else { return }
                    cont.resume(returning: error == nil ? state.bytes : 0)
                }
            )
        }
    }

    nonisolated static func heuristicByteSize(for asset: PHAsset) -> Int64 {
        if asset.mediaType == .video {
            return Int64(max(asset.duration, 1.0) * 1_800_000)
        }
        if asset.mediaType == .audio {
            return Int64(max(asset.duration, 1.0) * 128_000)
        }
        let pixels = max(Double(max(asset.pixelWidth, 0)) * Double(max(asset.pixelHeight, 0)), 1_500_000)
        return Int64(pixels * 0.35)
    }

    /// 删除资产 → 进入系统「最近删除」，30 天内可恢复。
    func deleteAssets(_ ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        guard assets.count > 0 else { return }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets)
        }
    }
}

private final class LockedByteState: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var accumulated: Int64 = 0

    func addBytes(_ delta: Int64) {
        lock.lock()
        accumulated += delta
        lock.unlock()
    }

    var bytes: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return accumulated
    }

    func tryFinish() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if finished { return false }
        finished = true
        return true
    }
}

// MARK: - 图库变更监听

extension PhotoLibraryService: PHPhotoLibraryChangeObserver {
    func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in
            await self.refreshAssetsAsync()
        }
    }
}

private extension CGImagePropertyOrientation {
    init(_ uiOrientation: UIImage.Orientation) {
        switch uiOrientation {
        case .up:            self = .up
        case .upMirrored:    self = .upMirrored
        case .down:          self = .down
        case .downMirrored:  self = .downMirrored
        case .left:          self = .left
        case .leftMirrored:  self = .leftMirrored
        case .right:         self = .right
        case .rightMirrored: self = .rightMirrored
        @unknown default:    self = .up
        }
    }
}

private final class LockedContinuationState: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false
    private var requestID: PHImageRequestID = PHInvalidImageRequestID

    func setRequestID(_ id: PHImageRequestID) {
        lock.lock()
        requestID = id
        lock.unlock()
    }

    func tryResume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if resumed { return false }
        resumed = true
        return true
    }
}
