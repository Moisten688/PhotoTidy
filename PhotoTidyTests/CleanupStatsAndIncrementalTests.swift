import XCTest
import Photos
import Combine
@testable import PhotoTidy

private final class StubPHAsset: PHAsset, @unchecked Sendable {
    private let stubID: String
    private let stubMediaType: PHAssetMediaType
    private let stubWidth: Int
    private let stubHeight: Int
    private let stubDuration: TimeInterval
    private let stubCreationDate: Date?

    init(
        id: String,
        mediaType: PHAssetMediaType = .image,
        pixelWidth: Int = 4032,
        pixelHeight: Int = 3024,
        duration: TimeInterval = 0,
        creationDate: Date? = nil
    ) {
        self.stubID = id
        self.stubMediaType = mediaType
        self.stubWidth = pixelWidth
        self.stubHeight = pixelHeight
        self.stubDuration = duration
        self.stubCreationDate = creationDate
        super.init()
    }

    override var localIdentifier: String { stubID }
    override var mediaType: PHAssetMediaType { stubMediaType }
    override var pixelWidth: Int { stubWidth }
    override var pixelHeight: Int { stubHeight }
    override var duration: TimeInterval { stubDuration }
    override var creationDate: Date? { stubCreationDate }
}

private func makeItem(_ id: String) -> PhotoItem {
    PhotoItem(id: id, asset: StubPHAsset(id: id))
}

private func makeVideo(
    _ id: String,
    duration: TimeInterval,
    at date: Date,
    width: Int = 1920,
    height: Int = 1080
) -> PhotoItem {
    PhotoItem(
        id: id,
        asset: StubPHAsset(
            id: id,
            mediaType: .video,
            pixelWidth: width,
            pixelHeight: height,
            duration: duration,
            creationDate: date
        )
    )
}

/// 累计节省空间统计、快照向后兼容与增量分组单元测试。
final class CleanupStatsAndIncrementalTests: XCTestCase {

    // MARK: - CleanupStatsStore

    @MainActor
    func testCleanupStatsAccumulationPersistenceAndReset() {
        let suite = "CleanupStatsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CleanupStatsStore(defaults: defaults, keyPrefix: "test.cleanup")
        XCTAssertEqual(store.totalSavedBytes, 0)
        XCTAssertEqual(store.totalDeletedCount, 0)
        XCTAssertEqual(store.formattedTotalSaved, "0 MB")
        XCTAssertEqual(store.equivalentPhotoCount, 0)

        store.recordDeletion(bytes: 0, count: 0)
        XCTAssertEqual(store.totalDeletedCount, 0)

        store.recordDeletion(bytes: 12_500_000, count: 3)
        XCTAssertEqual(store.totalSavedBytes, 12_500_000)
        XCTAssertEqual(store.totalDeletedCount, 3)
        XCTAssertEqual(store.lastSavedBytes, 12_500_000)
        XCTAssertEqual(store.lastDeletedCount, 3)
        XCTAssertGreaterThan(store.equivalentPhotoCount, 0)

        let reloaded = CleanupStatsStore(defaults: defaults, keyPrefix: "test.cleanup")
        XCTAssertEqual(reloaded.totalSavedBytes, 12_500_000)
        XCTAssertEqual(reloaded.totalDeletedCount, 3)

        reloaded.recordDeletion(bytes: 500_000_000, count: 2)
        XCTAssertEqual(reloaded.totalSavedBytes, 512_500_000)
        XCTAssertEqual(reloaded.totalDeletedCount, 5)
        XCTAssertTrue(reloaded.formattedTotalSaved.contains("MB"))

        reloaded.reset()
        XCTAssertEqual(reloaded.totalSavedBytes, 0)
        XCTAssertEqual(reloaded.totalDeletedCount, 0)
        XCTAssertEqual(reloaded.formattedTotalSaved, "0 MB")
    }

    func testHeuristicByteSizeCoversPhotosAndVideos() {
        let photo = StubPHAsset(id: "p1", mediaType: .image, pixelWidth: 4032, pixelHeight: 3024)
        let video = StubPHAsset(id: "v1", mediaType: .video, pixelWidth: 1920, pixelHeight: 1080, duration: 10)
        let audio = StubPHAsset(id: "a1", mediaType: .audio, pixelWidth: 0, pixelHeight: 0, duration: 5)

        XCTAssertGreaterThan(PhotoLibraryService.heuristicByteSize(for: photo), 4_000_000)
        XCTAssertGreaterThan(PhotoLibraryService.heuristicByteSize(for: video), 15_000_000)
        XCTAssertGreaterThan(PhotoLibraryService.heuristicByteSize(for: audio), 500_000)
    }

    // MARK: - SavedScanSnapshot 向后兼容

    func testSavedScanSnapshotDecodesLegacyJSONWithoutKnownAssetIDs() throws {
        let legacyJSON = """
        {
          "hasScanned": true,
          "selectedMode": "按城市",
          "locationGroups": [],
          "faceGroups": [],
          "burstGroups": [],
          "similarGroups": [],
          "syncedGroupIDs": ["loc-东京"]
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(SavedScanSnapshot.self, from: legacyJSON)
        XCTAssertTrue(decoded.hasScanned)
        XCTAssertEqual(decoded.syncedGroupIDs, ["loc-东京"])
        XCTAssertNil(decoded.knownAssetIDs)
    }

    func testSavedScanSnapshotRoundtripsKnownAssetIDs() throws {
        let snapshot = SavedScanSnapshot(
            hasScanned: true,
            selectedMode: ScanMode.people.rawValue,
            locationGroups: [],
            faceGroups: [],
            burstGroups: [],
            similarGroups: [],
            syncedGroupIDs: [],
            knownAssetIDs: ["a1", "a2", "a3"]
        )
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(SavedScanSnapshot.self, from: data)
        XCTAssertEqual(decoded.knownAssetIDs, ["a1", "a2", "a3"])
    }

    // MARK: - 增量分组归并

    func testLocationIncrementalMergeDeduplicatesUpdatesSubtitleAndKeepsSpecialBottom() {
        let old1 = makeItem("old1")
        let old2 = makeItem("old2")
        let noGpsOld = makeItem("nogps1")
        let existing: [PhotoGroup] = [
            PhotoGroup(id: "loc-东京都", kind: .location, title: "东京都", subtitle: "日本 · 2 张照片", items: [old1, old2]),
            PhotoGroup(id: "loc-no-gps", kind: .location, title: "无位置信息", subtitle: "照片未含 GPS 坐标 · 1 张", items: [noGpsOld])
        ]

        let newTokyo = makeItem("new-tokyo")
        let paris = makeItem("new-paris")
        let noGpsNew = makeItem("nogps2")
        let additions: [PhotoGroup] = [
            PhotoGroup(id: "loc-东京都", kind: .location, title: "东京都", subtitle: "日本 · 2 张照片", items: [newTokyo, old1]),
            PhotoGroup(id: "loc-巴黎", kind: .location, title: "巴黎", subtitle: "法国 · 1 张照片", items: [paris]),
            PhotoGroup(id: "loc-no-gps", kind: .location, title: "无位置信息", subtitle: "照片未含 GPS 坐标 · 1 张", items: [noGpsNew])
        ]

        let merged = LocationGroupingService.mergeGroups(existing: existing, additions: additions)
        XCTAssertEqual(merged.map(\.id), ["loc-东京都", "loc-巴黎", "loc-no-gps"])
        XCTAssertEqual(merged[0].items.map(\.id), ["new-tokyo", "old1", "old2"])
        XCTAssertEqual(merged[0].subtitle, "日本 · 3 张照片")
        XCTAssertEqual(merged[1].items.map(\.id), ["new-paris"])
        XCTAssertEqual(merged[2].items.map(\.id), ["nogps2", "nogps1"])
        XCTAssertEqual(merged[2].subtitle, "照片未含 GPS 坐标 · 2 张")
    }

    func testFaceIncrementalMergeUpdatesMatchedNewPeopleAndSpecialGroups() {
        let p1 = PhotoGroup(id: "person-1", kind: .people, title: "人物 1", subtitle: "2 张照片", items: [makeItem("a1"), makeItem("a2")])
        let p3 = PhotoGroup(id: "person-3", kind: .people, title: "人物 3", subtitle: "1 张照片", items: [makeItem("b1")])
        let other = PhotoGroup(id: "face-other-people", kind: .people, title: "其他人物照片", subtitle: "单次出现或侧脸 · 1 张", items: [makeItem("o1")])
        let none = PhotoGroup(id: "face-none", kind: .people, title: "无人物 / 风景物品", subtitle: "1 张", items: [makeItem("n1")])

        let existing = [p1, p3, other, none]
        XCTAssertEqual(FaceGroupingService.nextPersonIndex(from: existing), 4)

        let newPerson4 = PhotoGroup(
            id: "person-4",
            kind: .people,
            title: "人物 4",
            subtitle: "2 张照片",
            items: [makeItem("p4a"), makeItem("p4b")]
        )

        let merged = FaceGroupingService.mergeGroups(
            existing: existing,
            matchedByGroupID: ["person-1": [makeItem("a3")]],
            newPersonGroups: [newPerson4],
            otherFaceAdditions: [makeItem("o2")],
            systemSelfieAdditions: [makeItem("s1")],
            noFaceAdditions: [makeItem("n2")],
            customNames: ["person-3": "爸爸"]
        )

        let ids = merged.map(\.id)
        XCTAssertEqual(ids, ["person-1", "person-4", "person-3", "face-other-people", "face-system-selfies", "face-none"])
        XCTAssertEqual(merged.first { $0.id == "person-1" }?.items.map(\.id), ["a3", "a1", "a2"])
        XCTAssertEqual(merged.first { $0.id == "person-3" }?.title, "爸爸")
        XCTAssertEqual(merged.first { $0.id == "face-other-people" }?.items.map(\.id), ["o2", "o1"])
        XCTAssertEqual(merged.first { $0.id == "face-system-selfies" }?.items.map(\.id), ["s1"])
        XCTAssertEqual(merged.first { $0.id == "face-none" }?.items.map(\.id), ["n2", "n1"])
    }

    func testSimilarIncrementalMergeAppendsAddsNewGroupsAndSortsBySize() {
        let g1 = PhotoGroup(id: "sim-0", kind: .similar, title: "相似照片 · 组 1", subtitle: "2 张", items: [makeItem("s1"), makeItem("s2")])
        let g2 = PhotoGroup(id: "sim-1", kind: .similar, title: "相似照片 · 组 2", subtitle: "2 张", items: [makeItem("x1"), makeItem("x2")])
        let newFormed = PhotoGroup(id: "sim-inc-3", kind: .similar, title: "相似照片 · 组 3", subtitle: "4 张", items: [makeItem("n1"), makeItem("n2"), makeItem("n3"), makeItem("n4")])

        let merged = SimilarityService.mergeSimilarGroups(
            existing: [g1, g2],
            appendedToExisting: ["sim-1": [makeItem("x3")]],
            newlyFormedGroups: [newFormed]
        )

        XCTAssertEqual(merged.map(\.id), ["sim-inc-3", "sim-1", "sim-0"])
        XCTAssertEqual(merged[1].items.map(\.id), ["x3", "x1", "x2"])
        XCTAssertEqual(merged[1].subtitle, "3 张")
    }

    // MARK: - 取消分组 / 移除单张 / 相似视频聚类 / 快照兼容

    func testSavedScanSnapshotBackwardCompatAndRoundtripSimilarVideoGroups() throws {
        let legacyJSON = """
        {
          "hasScanned": true,
          "selectedMode": "按相似度",
          "locationGroups": [],
          "faceGroups": [],
          "burstGroups": [],
          "similarGroups": [],
          "syncedGroupIDs": []
        }
        """.data(using: .utf8)!

        let legacy = try JSONDecoder().decode(SavedScanSnapshot.self, from: legacyJSON)
        XCTAssertNil(legacy.similarVideoGroups)

        let videoSavedGroup = SavedGroup(from: PhotoGroup(
            id: "sim-video-0",
            kind: .similar,
            title: "相似视频 · 组 1",
            subtitle: "3 段视频",
            items: [makeItem("v1"), makeItem("v2"), makeItem("v3")]
        ))
        let snapshot = SavedScanSnapshot(
            hasScanned: true,
            selectedMode: ScanMode.similar.rawValue,
            locationGroups: [],
            faceGroups: [],
            burstGroups: [],
            similarGroups: [],
            similarVideoGroups: [videoSavedGroup],
            syncedGroupIDs: []
        )
        let encoded = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(SavedScanSnapshot.self, from: encoded)
        XCTAssertEqual(decoded.similarVideoGroups?.count, 1)
        XCTAssertEqual(decoded.similarVideoGroups?.first?.assetIDs, ["v1", "v2", "v3"])

        let restoredPartial = decoded.similarVideoGroups?.first?.restore(using: [
            "v1": makeItem("v1"),
            "v2": makeItem("v2")
        ])
        XCTAssertEqual(restoredPartial?.subtitle, "2 段视频")
    }

    func testClusterSimilarVideosGroupsRetakesAndExcludesUnrelated() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        // 第一组：第一段长 12 秒，第二段在结束后 4 秒开始拍（起始时间差 16s，但片尾间隔仅 4s）
        let v1 = makeVideo("v1", duration: 12.0, at: base)
        let v2 = makeVideo("v2", duration: 11.2, at: base.addingTimeInterval(16.0))
        // 第二组：1 小时后的另外两段同分辨率重拍
        let v3 = makeVideo("v3", duration: 5.0, at: base.addingTimeInterval(3600), width: 3840, height: 2160)
        let v4 = makeVideo("v4", duration: 5.4, at: base.addingTimeInterval(3608), width: 3840, height: 2160)
        let v5 = makeVideo("v5", duration: 5.1, at: base.addingTimeInterval(3616), width: 3840, height: 2160)
        // 无关孤立视频
        let solo = makeVideo("solo", duration: 30.0, at: base.addingTimeInterval(9000))
        // 非视频照片应被忽略
        let photo = makeItem("p1")

        let groups = SimilarityService.clusterSimilarVideos(
            from: [v1, v2, v3, v4, v5, solo, photo],
            timeWindowSeconds: 15
        )
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].items.count, 3)
        XCTAssertEqual(Set(groups[0].items.map(\.id)), Set(["v3", "v4", "v5"]))
        XCTAssertEqual(groups[0].subtitle, "3 段视频")
        XCTAssertTrue(groups[0].id.hasPrefix("sim-video-"))
        XCTAssertEqual(groups[0].kind, .similar)

        XCTAssertEqual(groups[1].items.count, 2)
        XCTAssertEqual(Set(groups[1].items.map(\.id)), Set(["v1", "v2"]))
        XCTAssertEqual(groups[1].subtitle, "2 段视频")
    }

    @MainActor
    func testDissolveGroupAndRemoveItemFromGroupAcrossServices() {
        let suite = "AppVMDissolveTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("vm-snapshot-\(UUID().uuidString).json")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tempFile)
        }

        let vm = AppViewModel(
            resultsStore: ScanResultsStore(fileURL: tempFile),
            cleanupStats: CleanupStatsStore(defaults: defaults, keyPrefix: "test.vm")
        )

        vm.locationService.groups = [
            PhotoGroup(id: "loc-东京", kind: .location, title: "东京", subtitle: "日本 · 2 张照片", items: [makeItem("a1"), makeItem("a2")]),
            PhotoGroup(id: "loc-巴黎", kind: .location, title: "巴黎", subtitle: "法国 · 1 张照片", items: [makeItem("b1")])
        ]
        vm.similarityService.similarGroups = [
            PhotoGroup(id: "sim-0", kind: .similar, title: "相似照片 · 组 1", subtitle: "2 张", items: [makeItem("s1"), makeItem("s2")])
        ]
        vm.similarityService.similarVideoGroups = [
            PhotoGroup(id: "sim-video-0", kind: .similar, title: "相似视频 · 组 1", subtitle: "3 段视频", items: [makeItem("v1"), makeItem("v2"), makeItem("v3")])
        ]
        vm.syncedGroupIDs = ["loc-东京", "loc-巴黎"]

        // 1. 从 3 段相似视频中移出 1 段 -> 保留 2 段并更新副标题
        vm.removeItemFromGroup(itemID: "v2", groupID: "sim-video-0")
        XCTAssertEqual(vm.similarityService.similarVideoGroups.count, 1)
        XCTAssertEqual(vm.similarityService.similarVideoGroups.first?.items.map(\.id), ["v1", "v3"])
        XCTAssertEqual(vm.similarityService.similarVideoGroups.first?.subtitle, "2 段视频")

        // 2. 从 2 张相似照片中移出 1 张 -> 不足 2 张自动解散该分组
        vm.removeItemFromGroup(itemID: "s1", groupID: "sim-0")
        XCTAssertTrue(vm.similarityService.similarGroups.isEmpty)

        // 3. 从地点分组中移出 1 张 -> 保留 1 张并保持国家前缀副标题
        vm.removeItemFromGroup(itemID: "a1", groupID: "loc-东京")
        XCTAssertEqual(vm.locationService.groups.first(where: { $0.id == "loc-东京" })?.items.map(\.id), ["a2"])
        XCTAssertEqual(vm.locationService.groups.first(where: { $0.id == "loc-东京" })?.subtitle, "日本 · 1 张照片")

        // 4. 取消整个分组（不影响其它分组，并清除同步标记）
        vm.dissolveGroup("loc-东京")
        XCTAssertEqual(vm.locationService.groups.map(\.id), ["loc-巴黎"])
        XCTAssertFalse(vm.syncedGroupIDs.contains("loc-东京"))
        XCTAssertTrue(vm.syncedGroupIDs.contains("loc-巴黎"))

        // 5. 批量移出剩余视频直到不足 2 段自动解散
        vm.removeItemsFromGroup(itemIDs: ["v1"], groupID: "sim-video-0")
        XCTAssertTrue(vm.similarityService.similarVideoGroups.isEmpty)
    }

    @MainActor
    func testSimilarPhotoAndVideoModesAndSyncBucketsAreSeparated() {
        XCTAssertEqual(ScanMode.allCases.map(\.rawValue), ["按城市", "按人物", "相似照片", "相似视频"])
        XCTAssertEqual(ScanMode.fromSaved("按相似度"), .similar)
        XCTAssertEqual(ScanMode.fromSaved("相似视频"), .similarVideo)
        XCTAssertEqual(ResultFilter.allCases.map(\.rawValue), ["全部", "地点", "人物", "相似照片", "相似视频"])

        let suite = "AppVMSeparationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("vm-sep-\(UUID().uuidString).json")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tempFile)
        }

        let vm = AppViewModel(
            resultsStore: ScanResultsStore(fileURL: tempFile),
            cleanupStats: CleanupStatsStore(defaults: defaults, keyPrefix: "test.sep")
        )
        vm.similarityService.burstGroups = [
            PhotoGroup(id: "burst-1", kind: .burst, title: "连拍", subtitle: "2 张", items: [makeItem("b1"), makeItem("b2")])
        ]
        vm.similarityService.similarGroups = [
            PhotoGroup(id: "sim-0", kind: .similar, title: "相似照片", subtitle: "2 张", items: [makeItem("p1"), makeItem("p2")])
        ]
        vm.similarityService.similarVideoGroups = [
            PhotoGroup(id: "sim-video-0", kind: .similar, title: "相似视频", subtitle: "2 段视频", items: [makeItem("v1"), makeItem("v2")])
        ]

        XCTAssertEqual(vm.syncableSimilarPhotoGroups.map(\.id), ["burst-1", "sim-0"])
        XCTAssertEqual(vm.syncableSimilarVideoGroups.map(\.id), ["sim-video-0"])
        XCTAssertEqual(vm.syncableSimilarAndBurstGroups.count, 3)
    }

    @MainActor
    func testCombineAndMergeSimilarPhotoGroupsDeduplicatesReassignsAndPersists() {
        let g1 = PhotoGroup(id: "sim-1", kind: .similar, title: "相似照片 · 组 1", subtitle: "2 张", items: [makeItem("p1"), makeItem("p2")])
        let g2 = PhotoGroup(id: "sim-2", kind: .similar, title: "相似照片 · 组 2", subtitle: "2 张", items: [makeItem("p2"), makeItem("p3")])
        let g3 = PhotoGroup(id: "sim-3", kind: .similar, title: "相似照片 · 组 3", subtitle: "2 张", items: [makeItem("p4"), makeItem("p5")])

        // 不足两组时为空操作
        let noop = SimilarityService.combineGroups([g1, g2, g3], orderedIDs: ["sim-1"])
        XCTAssertNil(noop.mergedGroup)
        XCTAssertEqual(noop.groups.count, 3)

        // 纯合并去重：g1 + g2 合并后保留 sim-1，去重 p2，共 3 张
        let pure = SimilarityService.combineGroups([g1, g2, g3], orderedIDs: ["sim-1", "sim-2"])
        XCTAssertEqual(pure.mergedGroup?.id, "sim-1")
        XCTAssertEqual(pure.mergedGroup?.items.map(\.id), ["p1", "p2", "p3"])
        XCTAssertEqual(pure.mergedGroup?.subtitle, "3 张")
        XCTAssertEqual(pure.dissolvedIDs, ["sim-2"])
        XCTAssertEqual(pure.groups.map(\.id), ["sim-1", "sim-3"])

        // 通过 AppViewModel 合并：验证同步标记清理、待清理组归属迁移与快照持久化
        let suite = "AppVMMergeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("vm-merge-\(UUID().uuidString).json")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tempFile)
        }

        let resultsStore = ScanResultsStore(fileURL: tempFile)
        let vm = AppViewModel(
            resultsStore: resultsStore,
            cleanupStats: CleanupStatsStore(defaults: defaults, keyPrefix: "test.merge")
        )
        vm.similarityService.similarGroups = [g1, g2, g3]
        vm.syncedGroupIDs = ["sim-1", "sim-2", "sim-3"]
        vm.reviewStore.mark("p4", groupID: "sim-3", action: .keep)

        let merged = vm.mergeSimilarPhotoGroups(selectedIDs: ["sim-1", "sim-3"])
        XCTAssertEqual(merged?.id, "sim-1")
        XCTAssertEqual(merged?.items.map(\.id), ["p1", "p2", "p4", "p5"])
        XCTAssertEqual(merged?.subtitle, "4 张")
        XCTAssertEqual(vm.similarityService.similarGroups.map(\.id), ["sim-1", "sim-2"])
        XCTAssertFalse(vm.syncedGroupIDs.contains("sim-1"))
        XCTAssertFalse(vm.syncedGroupIDs.contains("sim-3"))
        XCTAssertTrue(vm.syncedGroupIDs.contains("sim-2"))
        XCTAssertEqual(vm.reviewStore.pending.first(where: { $0.id == "p4" })?.groupID, "sim-1")

        let persisted = resultsStore.load()
        XCTAssertEqual(persisted?.similarGroups.count, 2)
        XCTAssertEqual(persisted?.similarGroups.first?.assetIDs, ["p1", "p2", "p4", "p5"])
    }

    // MARK: - 滚动与扫描性能防回归测试

    @MainActor
    func testProgressUpdatesDoNotEmitObjectWillChangeStorms() {
        let locService = LocationGroupingService()
        let faceService = FaceGroupingService()
        let simService = SimilarityService()

        var changeCount = 0
        var cancellables: Set<AnyCancellable> = []
        locService.objectWillChange.sink { _ in changeCount += 1 }.store(in: &cancellables)
        faceService.objectWillChange.sink { _ in changeCount += 1 }.store(in: &cancellables)
        simService.objectWillChange.sink { _ in changeCount += 1 }.store(in: &cancellables)

        locService.isWorking = true
        locService.progress = 0.5
        locService.statusDetail = "test"
        locService.isWorking = false

        faceService.progress = 0.7
        faceService.statusDetail = "face"

        simService.progress = 0.9
        simService.statusDetail = "sim"

        XCTAssertEqual(changeCount, 0)
    }

    @MainActor
    func testThumbnailCacheMissAndMetadataStorageEstimate() async {
        let suite = "AppVMPerfTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("vm-perf-\(UUID().uuidString).json")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tempFile)
        }

        let vm = AppViewModel(
            resultsStore: ScanResultsStore(fileURL: tempFile),
            cleanupStats: CleanupStatsStore(defaults: defaults, keyPrefix: "test.perf")
        )
        let miss = vm.library.cachedThumbnail(for: "non-existent-id", targetSize: CGSize(width: 210, height: 210))
        XCTAssertNil(miss)

        let emptyEstimate = await vm.estimateStorageBytes(forIDs: [], preferMetadataOnly: true)
        XCTAssertEqual(emptyEstimate, 0)
    }

    // MARK: - 合并保位与勾选排序回归测试

    func testCombineGroupsPreservesInPlacePositionInsteadOfResortingToTop() {
        let g1 = PhotoGroup(id: "sim-1", kind: .similar, title: "组 1", subtitle: "4 张", items: [makeItem("a1"), makeItem("a2"), makeItem("a3"), makeItem("a4")])
        let g2 = PhotoGroup(id: "sim-2", kind: .similar, title: "组 2", subtitle: "3 张", items: [makeItem("b1"), makeItem("b2"), makeItem("b3")])
        let g3 = PhotoGroup(id: "sim-3", kind: .similar, title: "组 3", subtitle: "2 张", items: [makeItem("c1"), makeItem("c2")])
        let g4 = PhotoGroup(id: "sim-4", kind: .similar, title: "组 4", subtitle: "2 张", items: [makeItem("d1"), makeItem("d2")])
        let g5 = PhotoGroup(id: "sim-5", kind: .similar, title: "组 5", subtitle: "2 张", items: [makeItem("e1"), makeItem("e2")])

        // 合并位于中间的 2 张组（sim-3 与 sim-4 -> 4 张）时，应保留在 sim-3 原浏览位置，不能因张数变大跳到顶部
        let outcome = SimilarityService.combineGroups([g1, g2, g3, g4, g5], orderedIDs: ["sim-3", "sim-4"])
        XCTAssertEqual(outcome.mergedGroup?.id, "sim-3")
        XCTAssertEqual(outcome.mergedGroup?.items.count, 4)
        XCTAssertEqual(outcome.dissolvedIDs, ["sim-4"])
        XCTAssertEqual(outcome.groups.map(\.id), ["sim-1", "sim-2", "sim-3", "sim-5"])
    }

    func testPreferredMergeOrderAdaptsToAdjacentVsDistantSelections() {
        let groups = (1...6).map { i in
            PhotoGroup(id: "sim-\(i)", kind: .similar, title: "组 \(i)", subtitle: "2 张", items: [makeItem("x\(i)a"), makeItem("x\(i)b")])
        }

        // 同屏相邻勾选（sim-4, sim-3）：主组保留在最上方 sim-3，零上方位移
        let nearby = SimilarityService.preferredMergeOrder(
            groups: groups,
            selectionOrder: ["sim-4", "sim-3"],
            selectedIDs: ["sim-3", "sim-4"]
        )
        XCTAssertEqual(nearby, ["sim-3", "sim-4"])

        // 跨屏先选上方 sim-1、下滑到 sim-6 再点选：主组停留在当前浏览的 sim-6 处
        let distant = SimilarityService.preferredMergeOrder(
            groups: groups,
            selectionOrder: ["sim-1", "sim-6"],
            selectedIDs: ["sim-1", "sim-6"]
        )
        XCTAssertEqual(distant, ["sim-6", "sim-1"])
    }
}
