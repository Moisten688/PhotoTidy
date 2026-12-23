import Foundation
import Photos
import Combine

/// 用户可选择的分组模式。
enum ScanMode: String, CaseIterable, Identifiable {
    case location     = "按城市"
    case people       = "按人物"
    case similar      = "相似照片"
    case similarVideo = "相似视频"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .location:     return "mappin.and.ellipse"
        case .people:       return "person.2.fill"
        case .similar:      return "photo.on.rectangle.angled"
        case .similarVideo: return "video.fill"
        }
    }

    var actionTitle: String {
        switch self {
        case .location:     return "按城市整理"
        case .people:       return "按人物整理"
        case .similar:      return "查找相似照片"
        case .similarVideo: return "查找相似视频"
        }
    }

    /// 兼容旧版本快照中的 "按相似度" 等枚举持久化值。
    static func fromSaved(_ raw: String) -> ScanMode? {
        if let exact = ScanMode(rawValue: raw) {
            return exact
        }
        if raw == "按相似度" {
            return .similar
        }
        return nil
    }
}

/// 分组结果页筛选项（将相似照片与相似视频拆分为独立栏目）。
enum ResultFilter: String, CaseIterable, Identifiable {
    case all          = "全部"
    case location     = "地点"
    case people       = "人物"
    case similarPhoto = "相似照片"
    case similarVideo = "相似视频"

    var id: String { rawValue }
}

/// 全局视图模型：协调图库服务、分组持久化、原生相簿同步、删除与待清理队列。
@MainActor
final class AppViewModel: ObservableObject {
    @Published var library = PhotoLibraryService.shared
    @Published var locationService = LocationGroupingService()
    @Published var faceService = FaceGroupingService()
    @Published var similarityService = SimilarityService()
    @Published var reviewStore = ReviewStore()
    @Published var cleanupStats: CleanupStatsStore

    @Published var hasScanned = false
    @Published var scanning = false
    @Published var isAutoGrouping = false
    @Published var autoGroupingMessage: String?

    /// 当前选中的分组模式。
    @Published var selectedMode: ScanMode = .location
    /// 结果页当前聚焦的分类筛选。
    @Published var activeResultFilter: ResultFilter = .all

    /// 扫描进度 0…1。
    @Published var scanProgress: Double = 0
    /// 扫描阶段描述。
    @Published var scanStage: String = ""

    /// 系统相簿同步状态。
    @Published var syncingAlbums = false
    @Published var syncProgress: Double = 0
    @Published var syncStage: String = ""
    @Published var syncedGroupIDs: Set<String> = []
    @Published var lastSyncSummary: AlbumSyncSummary?

    // 分组设置
    @Published var locationGranularity: LocationGroupingService.Granularity = .city
    @Published var similarityThreshold: Float = 0.35

    private let resultsStore: ScanResultsStore
    private var cancellables: Set<AnyCancellable> = []
    private var didRestoreSnapshot = false
    private var knownAssetIDs: Set<String> = []

    init(
        resultsStore: ScanResultsStore = ScanResultsStore(),
        cleanupStats: CleanupStatsStore? = nil
    ) {
        let resolvedStats = cleanupStats ?? CleanupStatsStore()
        self.resultsStore = resultsStore
        self.cleanupStats = resolvedStats
        // 转发所有子 ObservableObject 的变化，避免嵌套 ObservableObject 不刷新 SwiftUI 视图
        library.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        locationService.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        faceService.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        similarityService.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        reviewStore.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        resolvedStats.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // 图库资产首次就绪时自动恢复上次保存的分组
        library.$allAssets
            .sink { [weak self] assets in
                guard let self else { return }
                self.handleAssetsUpdated(assets)
            }
            .store(in: &cancellables)
    }

    // MARK: - 分组扫描

    /// 按选中模式执行分组，并持久化结果。
    @discardableResult
    func scan(mode: ScanMode? = nil) async -> ScanMode {
        let targetMode = mode ?? selectedMode
        selectedMode = targetMode
        scanning = true
        scanProgress = 0
        scanStage = "正在准备…"
        defer {
            scanning = false
        }

        await library.refreshAssetsAsync()
        let items = library.allAssets

        // 连拍总是做（几乎无开销）
        similarityService.buildBurstGroups(from: items)

        switch targetMode {
        case .location:
            scanStage = "正在分析拍摄地点…"
            let locRef = locationService
            let progressTask = Task {
                await pollProgress(
                    getProgress: { locRef.progress },
                    getDetail: { locRef.statusDetail }
                )
            }
            await locationService.buildGroups(from: items, granularity: locationGranularity)
            progressTask.cancel()
            scanProgress = 1.0
            activeResultFilter = .location

        case .people:
            scanStage = "正在检测人物…"
            let faceRef = faceService
            let progressTask = Task {
                await pollProgress(
                    getProgress: { faceRef.progress },
                    getDetail: { faceRef.statusDetail }
                )
            }
            await faceService.buildGroups(from: items, library: library)
            progressTask.cancel()
            scanProgress = 1.0
            activeResultFilter = .people

        case .similar:
            scanStage = "正在分析相似照片…"
            let simRef = similarityService
            let progressTask = Task {
                await pollProgress(
                    getProgress: { simRef.progress },
                    getDetail: { simRef.statusDetail }
                )
            }
            await similarityService.buildSimilarGroups(
                from: items, library: library, threshold: similarityThreshold)
            progressTask.cancel()
            scanProgress = 1.0
            activeResultFilter = .similarPhoto

        case .similarVideo:
            scanStage = "正在分析相似视频…"
            let simRef = similarityService
            let progressTask = Task {
                await pollProgress(
                    getProgress: { simRef.progress },
                    getDetail: { simRef.statusDetail }
                )
            }
            await similarityService.buildSimilarVideoGroups(
                from: items, library: library, threshold: similarityThreshold)
            progressTask.cancel()
            scanProgress = 1.0
            activeResultFilter = .similarVideo
        }

        scanStage = "完成！"
        hasScanned = true
        didRestoreSnapshot = true
        autoGroupingMessage = nil
        knownAssetIDs = Set(items.map(\.id))
        saveSnapshot()
        return targetMode
    }

    /// 轮询子服务的进度，更新 UI。
    private func pollProgress(
        getProgress: @escaping @Sendable () -> Double,
        getDetail: @escaping @Sendable () -> String
    ) async {
        while !Task.isCancelled {
            let p = getProgress()
            let detail = getDetail()
            let pct = Int(p * 100)
            let nextStage = detail.isEmpty ? "正在分析… \(pct)%" : "\(detail) (\(pct)%)"
            if abs(scanProgress - p) >= 0.005 || (p == 0 && scanProgress != 0) || (p >= 1 && scanProgress < 1) {
                scanProgress = p
            }
            if scanStage != nextStage {
                scanStage = nextStage
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    // MARK: - 删除（立即删除 + 待清理确认）

    /// 从「待清理」队列确认删除（只有系统删除成功后才清理队列并同步分组）。
    func applyDeletions() async -> Bool {
        let ids = reviewStore.deleteIDs
        guard !ids.isEmpty else { return false }
        return await deleteAssetsNow(ids)
    }

    /// 估算一组资产占用的本地存储空间（字节）。
    func estimateStorageBytes(forIDs ids: [String], preferMetadataOnly: Bool = false) async -> Int64 {
        await library.estimateStorageBytes(forIDs: ids, preferMetadataOnly: preferMetadataOnly)
    }

    /// 直接删除指定照片/视频（进入 iOS「最近删除」，30 天可恢复），并累计记录节省的空间。
    @discardableResult
    func deleteAssetsNow(_ ids: [String]) async -> Bool {
        guard !ids.isEmpty else { return false }
        let deletedSet = Set(ids)
        let matchingItems = library.allAssets.filter { deletedSet.contains($0.id) }
        let estimatedBytes: Int64
        if !matchingItems.isEmpty {
            estimatedBytes = await library.estimateStorageBytes(for: matchingItems)
        } else {
            estimatedBytes = await library.estimateStorageBytes(forIDs: ids)
        }

        do {
            try await library.deleteAssets(ids)
            let actualCount = matchingItems.isEmpty ? deletedSet.count : matchingItems.count
            cleanupStats.recordDeletion(bytes: estimatedBytes, count: actualCount)
            reviewStore.removeIDs(deletedSet)
            pruneDeletedAssets(deletedSet)
            knownAssetIDs.subtract(deletedSet)
            await library.refreshAssetsAsync()
            saveSnapshot()
            return true
        } catch {
            // 用户取消系统删除确认弹窗或发生错误时，不清除队列与分组，也不计入节省空间
            return false
        }
    }

    // MARK: - iOS 原生相簿同步

    /// 可同步到原生相簿的地点分组（排除“未知地点”和“无位置信息”）。
    var syncableLocationGroups: [PhotoGroup] {
        locationService.groups.filter { $0.id != "loc-unknown" && $0.id != "loc-no-gps" && !$0.items.isEmpty }
    }

    /// 可同步到原生相簿的人物分组（排除“无人物”分组）。
    var syncablePeopleGroups: [PhotoGroup] {
        faceService.groups.filter { $0.id != "face-none" && !$0.items.isEmpty }
    }

    /// 重命名人物分组（支持本地持久化）。
    func renamePersonGroup(id: String, to newName: String) {
        faceService.renamePersonGroup(id: id, to: newName)
        saveSnapshot()
    }

    // MARK: - 分组管理（取消分组 / 移除单张）

    /// 取消（解散）整个分组，不删除照片本身，仅从分组列表中移除该分组。
    func dissolveGroup(_ groupID: String) {
        locationService.groups.removeAll { $0.id == groupID }
        faceService.groups.removeAll { $0.id == groupID }
        similarityService.burstGroups.removeAll { $0.id == groupID }
        similarityService.similarGroups.removeAll { $0.id == groupID }
        similarityService.similarVideoGroups.removeAll { $0.id == groupID }
        syncedGroupIDs.remove(groupID)
        saveSnapshot()
    }

    /// 将单张照片/视频从指定分组中移出，不删除照片本身。
    /// 若相似/连拍分组移除后少于 2 张则自动解散该分组。
    func removeItemFromGroup(itemID: String, groupID: String) {
        removeItemsFromGroup(itemIDs: [itemID], groupID: groupID)
    }

    /// 批量将多张照片/视频从指定分组中移出，不删除原文件。
    func removeItemsFromGroup(itemIDs: Set<String>, groupID: String) {
        guard !itemIDs.isEmpty else { return }
        applyGroupTransform { groups in
            groups.compactMap { g in
                guard g.id == groupID else { return g }
                return Self.filteredGroup(g) { !itemIDs.contains($0.id) }
            }
        }
        saveSnapshot()
    }

    /// 便捷检索当前任意分组（含地点、人物、连拍、相似照片与相似视频）。
    var allGroups: [PhotoGroup] {
        locationService.groups
            + faceService.groups
            + similarityService.burstGroups
            + similarityService.similarGroups
            + similarityService.similarVideoGroups
    }

    func group(withID id: String) -> PhotoGroup? {
        allGroups.first { $0.id == id }
    }

    /// 将多个相似照片分组（按 `orderedIDs` 顺序，首项作为保留主组）合并为一组。
    @discardableResult
    func mergeSimilarPhotoGroups(orderedIDs: [String]) -> PhotoGroup? {
        let outcome = SimilarityService.combineGroups(
            similarityService.similarGroups,
            orderedIDs: orderedIDs
        )
        guard let merged = outcome.mergedGroup else { return nil }
        similarityService.similarGroups = outcome.groups
        for id in orderedIDs {
            syncedGroupIDs.remove(id)
        }
        reviewStore.reassignGroupIDs(from: Set(outcome.dissolvedIDs), to: merged.id)
        saveSnapshot()
        return merged
    }

    /// 将选中的集合按现有组尺寸（优先大组、其次原列表顺序）合并为一组相似照片。
    @discardableResult
    func mergeSimilarPhotoGroups(selectedIDs: Set<String>) -> PhotoGroup? {
        let ordered = similarityService.similarGroups
            .filter { selectedIDs.contains($0.id) }
            .map(\.id)
        return mergeSimilarPhotoGroups(orderedIDs: ordered)
    }

    /// 可同步到原生相簿的相似照片与连拍分组。
    var syncableSimilarPhotoGroups: [PhotoGroup] {
        (similarityService.burstGroups + similarityService.similarGroups).filter { !$0.items.isEmpty }
    }

    /// 可同步到原生相簿的相似视频分组。
    var syncableSimilarVideoGroups: [PhotoGroup] {
        similarityService.similarVideoGroups.filter { !$0.items.isEmpty }
    }

    /// 可同步到原生相簿的相似/连拍/相似视频分组总集。
    var syncableSimilarAndBurstGroups: [PhotoGroup] {
        syncableSimilarPhotoGroups + syncableSimilarVideoGroups
    }

    /// 将指定分组整理到 iOS 原生「照片」App 的「我的相簿」中。
    func syncGroupsToSystemAlbums(_ groups: [PhotoGroup]) async -> AlbumSyncSummary {
        let targets = groups.filter { $0.id != "loc-unknown" && $0.id != "loc-no-gps" && !$0.items.isEmpty }
        guard !targets.isEmpty else {
            return AlbumSyncSummary(albumsProcessed: 0, photosAdded: 0, failedCount: 0)
        }

        syncingAlbums = true
        syncProgress = 0
        syncStage = "正在同步到 iOS 相簿…"
        defer { syncingAlbums = false }

        let summary = await library.syncGroupsToSystemAlbums(targets) { [weak self] done, total, currentTitle in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncProgress = Double(done) / Double(max(total, 1))
                if currentTitle.isEmpty {
                    self.syncStage = "同步完成"
                } else {
                    self.syncStage = "正在写入相簿「\(currentTitle)」(\(done + 1)/\(total))"
                }
            }
        }

        if summary.failedCount < targets.count {
            for g in targets {
                syncedGroupIDs.insert(g.id)
            }
            saveSnapshot()
        }
        lastSyncSummary = summary
        return summary
    }

    /// 将单个分组保存到系统相簿。
    @discardableResult
    func saveGroupToSystemAlbum(_ group: PhotoGroup) async -> Int? {
        let title = PhotoLibraryService.systemAlbumTitle(for: group)
        do {
            let added = try await library.saveToAlbum(title: title, assetIDs: group.items.map(\.id))
            syncedGroupIDs.insert(group.id)
            saveSnapshot()
            return added
        } catch {
            return nil
        }
    }

    /// 创建或保存到自定义命名的系统相簿（用于图库多选保存）。
    @discardableResult
    func saveAssetsToCustomAlbum(title: String, assetIDs: [String]) async -> Int? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !assetIDs.isEmpty else { return nil }
        return try? await library.saveToAlbum(title: trimmed, assetIDs: assetIDs)
    }

    // MARK: - 分组持久化与同步维护

    func saveSnapshot() {
        let snapshot = SavedScanSnapshot(
            hasScanned: hasScanned,
            selectedMode: selectedMode.rawValue,
            locationGroups: locationService.groups.map(SavedGroup.init(from:)),
            faceGroups: faceService.groups.map(SavedGroup.init(from:)),
            burstGroups: similarityService.burstGroups.map(SavedGroup.init(from:)),
            similarGroups: similarityService.similarGroups.map(SavedGroup.init(from:)),
            similarVideoGroups: similarityService.similarVideoGroups.map(SavedGroup.init(from:)),
            syncedGroupIDs: Array(syncedGroupIDs),
            knownAssetIDs: knownAssetIDs.isEmpty ? nil : Array(knownAssetIDs)
        )
        resultsStore.save(snapshot)
    }

    func clearSavedResults() {
        resultsStore.clear()
        locationService.groups = []
        faceService.groups = []
        similarityService.burstGroups = []
        similarityService.similarGroups = []
        similarityService.similarVideoGroups = []
        syncedGroupIDs = []
        knownAssetIDs = []
        autoGroupingMessage = nil
        hasScanned = false
    }

    private func handleAssetsUpdated(_ assets: [PhotoItem]) {
        guard !assets.isEmpty else {
            if hasScanned {
                pruneMissingAssets(keeping: [])
                knownAssetIDs = []
            }
            return
        }

        if !didRestoreSnapshot {
            didRestoreSnapshot = true
            restoreSnapshot(using: assets)
        }

        guard hasScanned else { return }

        // 若用户在系统相册外部删除了照片，同步裁剪分组内的失效条目
        let validIDs = Set(assets.map(\.id))
        pruneMissingAssets(keeping: validIDs)
        knownAssetIDs.formIntersection(validIDs)

        // 若旧照片已完成过分组，且检测到新增照片/视频，则自动触发增量分组，无需用户二次点击
        let newItems = assets.filter { !knownAssetIDs.contains($0.id) }
        if !newItems.isEmpty && !scanning && !isAutoGrouping {
            for item in newItems {
                knownAssetIDs.insert(item.id)
            }
            Task {
                await self.autoGroupNewItems(newItems, allAssets: assets)
            }
        }
    }

    private func autoGroupNewItems(_ newItems: [PhotoItem], allAssets: [PhotoItem]) async {
        guard hasScanned, !newItems.isEmpty, !isAutoGrouping else { return }
        isAutoGrouping = true
        defer { isAutoGrouping = false }

        let latestAll = library.allAssets.isEmpty ? allAssets : library.allAssets
        similarityService.buildBurstGroups(from: latestAll)

        if !locationService.groups.isEmpty {
            await locationService.appendItems(newItems, granularity: locationGranularity)
        }
        if !faceService.groups.isEmpty {
            await faceService.appendItems(newItems, allItems: latestAll, library: library)
        }
        if !similarityService.similarGroups.isEmpty {
            await similarityService.appendSimilarItems(
                newItems,
                allItems: latestAll,
                library: library,
                threshold: similarityThreshold
            )
        }
        if !similarityService.similarVideoGroups.isEmpty || selectedMode == .similarVideo {
            if newItems.contains(where: { $0.mediaType == .video }) {
                await similarityService.buildSimilarVideoGroups(
                    from: latestAll,
                    library: library,
                    threshold: similarityThreshold
                )
            }
        }

        saveSnapshot()

        let msg = "已自动将 \(newItems.count) 项新增照片/视频归入分组"
        autoGroupingMessage = msg
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if self.autoGroupingMessage == msg {
                self.autoGroupingMessage = nil
            }
        }
    }

    private func restoreSnapshot(using assets: [PhotoItem]) {
        guard let snapshot = resultsStore.load() else { return }
        let assetMap = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) })

        if let mode = ScanMode.fromSaved(snapshot.selectedMode) {
            selectedMode = mode
        }

        locationService.groups = snapshot.locationGroups.compactMap { $0.restore(using: assetMap) }
        faceService.groups = snapshot.faceGroups.compactMap { $0.restore(using: assetMap) }
        similarityService.burstGroups = snapshot.burstGroups.compactMap { $0.restore(using: assetMap) }
        similarityService.similarGroups = snapshot.similarGroups.compactMap { $0.restore(using: assetMap) }
        similarityService.similarVideoGroups = (snapshot.similarVideoGroups ?? []).compactMap { $0.restore(using: assetMap) }
        syncedGroupIDs = Set(snapshot.syncedGroupIDs)

        let hasAnyGroups = !locationService.groups.isEmpty
            || !faceService.groups.isEmpty
            || !similarityService.burstGroups.isEmpty
            || !similarityService.similarGroups.isEmpty
            || !similarityService.similarVideoGroups.isEmpty
        hasScanned = snapshot.hasScanned && hasAnyGroups

        if hasScanned {
            if let savedKnown = snapshot.knownAssetIDs {
                knownAssetIDs = Set(savedKnown)
            } else {
                // 兼容老版本快照升级：以当前已恢复图库为基线，后续新增立即生效
                knownAssetIDs = Set(assets.map(\.id))
                saveSnapshot()
            }
        }
    }

    private func pruneDeletedAssets(_ deletedIDs: Set<String>) {
        applyGroupTransform { groups in
            Self.transformGroups(groups) { !deletedIDs.contains($0.id) }
        }
    }

    private func pruneMissingAssets(keeping validIDs: Set<String>) {
        let beforeCount = totalGroupedItemCount
        applyGroupTransform { groups in
            Self.transformGroups(groups) { validIDs.contains($0.id) }
        }
        if totalGroupedItemCount != beforeCount {
            saveSnapshot()
        }
    }

    private func applyGroupTransform(_ transform: ([PhotoGroup]) -> [PhotoGroup]) {
        locationService.groups = transform(locationService.groups)
        faceService.groups = transform(faceService.groups)
        similarityService.burstGroups = transform(similarityService.burstGroups)
        similarityService.similarGroups = transform(similarityService.similarGroups)
        similarityService.similarVideoGroups = transform(similarityService.similarVideoGroups)
    }

    private var totalGroupedItemCount: Int {
        allGroups.reduce(0) { $0 + $1.items.count }
    }

    private static func transformGroups(
        _ groups: [PhotoGroup],
        keeping predicate: (PhotoItem) -> Bool
    ) -> [PhotoGroup] {
        groups.compactMap { filteredGroup($0, keeping: predicate) }
    }

    private static func filteredGroup(
        _ group: PhotoGroup,
        keeping predicate: (PhotoItem) -> Bool
    ) -> PhotoGroup? {
        let remaining = group.items.filter(predicate)
        let minRequired = (group.kind == .burst || group.kind == .similar) ? 2 : 1
        guard remaining.count >= minRequired else { return nil }
        let subtitle = updatedSubtitle(for: group, newCount: remaining.count)
        return PhotoGroup(
            id: group.id,
            kind: group.kind,
            title: group.title,
            subtitle: subtitle,
            items: remaining
        )
    }

    private static func updatedSubtitle(for group: PhotoGroup, newCount: Int) -> String {
        guard newCount != group.items.count else { return group.subtitle }
        if group.id.hasPrefix("sim-video-") {
            return "\(newCount) 段视频"
        }
        switch group.kind {
        case .location:
            if group.id == "loc-unknown" {
                return "地址解析失败 · \(newCount) 张"
            }
            if group.id == "loc-no-gps" {
                return "照片未含 GPS 坐标 · \(newCount) 张"
            }
            let parts = group.subtitle.components(separatedBy: " · ")
            if parts.count >= 2, !parts[0].isEmpty {
                return "\(parts[0]) · \(newCount) 张照片"
            }
            return "\(newCount) 张照片"
        case .people:
            if group.id == "face-other-people" {
                return "单次出现或侧脸 · \(newCount) 张"
            }
            return "\(newCount) 张照片"
        case .burst, .similar:
            return "\(newCount) 张"
        }
    }
}
