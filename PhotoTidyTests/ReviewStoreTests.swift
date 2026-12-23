import XCTest
@testable import PhotoTidy

/// 待清理队列测试：标记、覆盖、撤销、清空、分区、持久化、边界与错误场景。
final class ReviewStoreTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!
    private var store: ReviewStore!

    override func setUp() {
        super.setUp()
        suiteName = "PhotoTidyTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        store = ReviewStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        store = nil
        suiteName = nil
        super.tearDown()
    }

    // MARK: - 基础行为

    func testInitialStateIsEmpty() {
        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertEqual(store.deleteCount, 0)
        XCTAssertEqual(store.keepCount, 0)
    }

    func testMarkDeleteAddsPending() {
        store.mark("p1", groupID: "g1", action: .delete)
        XCTAssertEqual(store.pending.count, 1)
        XCTAssertEqual(store.pending.first?.action, .delete)
        XCTAssertEqual(store.deleteIDs, ["p1"])
        XCTAssertTrue(store.keepIDs.isEmpty)
    }

    func testMarkOverwritesSameItem() {
        store.mark("p1", groupID: "g1", action: .keep)
        store.mark("p1", groupID: "g1", action: .delete)
        XCTAssertEqual(store.pending.count, 1)
        XCTAssertEqual(store.pending.first?.action, .delete)
    }

    // MARK: - 撤销与清空

    func testUndoRemovesItem() {
        store.mark("p1", groupID: "g1", action: .delete)
        store.undo("p1")
        XCTAssertTrue(store.pending.isEmpty)
    }

    func testUndoNonexistentIsNoop() {
        store.mark("p1", groupID: "g1", action: .delete)
        store.undo("nonexistent")
        XCTAssertEqual(store.pending.count, 1)
    }

    func testClearAll() {
        store.mark("p1", groupID: "g1", action: .delete)
        store.mark("p2", groupID: "g2", action: .keep)
        store.clearAll()
        XCTAssertTrue(store.pending.isEmpty)
    }

    // MARK: - 分区

    func testDeleteAndKeepPartitioning() {
        store.mark("p1", groupID: "g1", action: .delete)
        store.mark("p2", groupID: "g2", action: .keep)
        store.mark("p3", groupID: "g3", action: .delete)
        XCTAssertEqual(Set(store.deleteIDs), ["p1", "p3"])
        XCTAssertEqual(store.keepIDs, ["p2"])
        XCTAssertEqual(store.deleteCount, 2)
        XCTAssertEqual(store.keepCount, 1)
    }

    func testActionLookup() {
        store.mark("p1", groupID: "g1", action: .delete)
        XCTAssertEqual(store.action(for: "p1"), .delete)
        XCTAssertNil(store.action(for: "missing"))
    }

    // MARK: - 持久化

    func testPersistenceAcrossInstances() {
        store.mark("p1", groupID: "g1", action: .delete)
        store.mark("p2", groupID: "g2", action: .keep)

        let reloaded = ReviewStore(defaults: defaults)
        XCTAssertEqual(reloaded.pending.count, 2)
        XCTAssertEqual(reloaded.deleteCount, 1)
        XCTAssertEqual(reloaded.keepCount, 1)
        XCTAssertEqual(reloaded.pending.first { $0.id == "p1" }?.action, .delete)
        XCTAssertEqual(reloaded.pending.first { $0.id == "p2" }?.groupID, "g2")
    }
}
