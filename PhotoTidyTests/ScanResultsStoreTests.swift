import XCTest
@testable import PhotoTidy

/// 分组快照持久化、系统相簿命名、待清理列表批量移除测试。
final class ScanResultsStoreTests: XCTestCase {

    private var tempURL: URL!
    private var store: ScanResultsStore!

    override func setUp() {
        super.setUp()
        tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScanResultsStoreTests-\(UUID().uuidString).json")
        store = ScanResultsStore(fileURL: tempURL)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempURL)
        store = nil
        tempURL = nil
        super.tearDown()
    }

    func testSaveAndLoadSnapshotRoundtrip() throws {
        let savedGroup = SavedGroup(from: PhotoGroup(
            id: "loc-东京",
            kind: .location,
            title: "东京都",
            subtitle: "日本 · 3 张照片",
            items: []
        ))
        XCTAssertEqual(savedGroup.id, "loc-东京")
        XCTAssertEqual(savedGroup.kind, "location")

        let manualGroup = try JSONDecoder().decode(
            SavedGroup.self,
            from: """
            {"id":"loc-东京","kind":"location","title":"东京都","subtitle":"日本 · 2 张照片","assetIDs":["a1","a2"]}
            """.data(using: .utf8)!
        )

        let snapshot = SavedScanSnapshot(
            hasScanned: true,
            selectedMode: ScanMode.location.rawValue,
            locationGroups: [manualGroup],
            faceGroups: [],
            burstGroups: [],
            similarGroups: [],
            syncedGroupIDs: ["loc-东京"]
        )
        store.save(snapshot)

        let loaded = store.load()
        XCTAssertNotNil(loaded)
        XCTAssertTrue(loaded?.hasScanned == true)
        XCTAssertEqual(loaded?.selectedMode, ScanMode.location.rawValue)
        XCTAssertEqual(loaded?.locationGroups.first?.assetIDs, ["a1", "a2"])
        XCTAssertEqual(loaded?.syncedGroupIDs, ["loc-东京"])

        store.clear()
        XCTAssertNil(store.load())
    }

    func testSystemAlbumTitleMapping() {
        let loc = PhotoGroup(id: "1", kind: .location, title: "巴黎", subtitle: "5 张", items: [])
        let people = PhotoGroup(id: "2", kind: .people, title: "自拍（1 人）", subtitle: "3 张", items: [])
        let burst = PhotoGroup(id: "3", kind: .burst, title: "连拍", subtitle: "4 张", items: [])
        let sim = PhotoGroup(id: "4", kind: .similar, title: "相似照片 · 组 1", subtitle: "2 张", items: [])

        XCTAssertEqual(PhotoLibraryService.systemAlbumTitle(for: loc), "📍 巴黎")
        XCTAssertEqual(PhotoLibraryService.systemAlbumTitle(for: people), "👤 自拍（1 人）")
        XCTAssertEqual(PhotoLibraryService.systemAlbumTitle(for: burst), "🎞️ 连拍")
        XCTAssertEqual(PhotoLibraryService.systemAlbumTitle(for: sim), "✨ 相似照片 · 组 1")
    }

    func testReviewStoreRemoveIDs() {
        let suite = "ReviewStoreRemoveTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let review = ReviewStore(defaults: defaults)
        review.mark("p1", groupID: "g1", action: .delete)
        review.mark("p2", groupID: "g1", action: .keep)
        review.mark("p3", groupID: "g2", action: .delete)

        review.removeIDs(["p1", "p3"])
        XCTAssertEqual(review.pending.count, 1)
        XCTAssertEqual(review.pending.first?.id, "p2")
    }
}
