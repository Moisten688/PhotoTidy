import XCTest
@testable import PhotoTidy

/// 数据模型测试：分组类型枚举、分组结构、待处理条目编解码。
final class ModelsTests: XCTestCase {

    // MARK: - GroupKind

    func testGroupKindDisplayNames() {
        XCTAssertEqual(GroupKind.location.displayName, "地点")
        XCTAssertEqual(GroupKind.people.displayName, "人物")
        XCTAssertEqual(GroupKind.burst.displayName, "连拍")
        XCTAssertEqual(GroupKind.similar.displayName, "相似照片")
    }

    func testGroupKindSystemImagesNonEmpty() {
        for kind in GroupKind.allCases {
            XCTAssertFalse(kind.systemImage.isEmpty, "\(kind) 的图标名不应为空")
        }
    }

    func testGroupKindAllCasesCount() {
        XCTAssertEqual(GroupKind.allCases.count, 4)
    }

    // MARK: - PhotoGroup

    func testEmptyGroupCoverIsNil() {
        let group = PhotoGroup(id: "g", kind: .similar, title: "t", subtitle: "s", items: [])
        XCTAssertNil(group.cover)
        XCTAssertTrue(group.items.isEmpty)
    }

    func testGroupFieldsPreserved() {
        let group = PhotoGroup(id: "g1", kind: .location, title: "北京", subtitle: "10 张", items: [])
        XCTAssertEqual(group.id, "g1")
        XCTAssertEqual(group.kind, .location)
        XCTAssertEqual(group.title, "北京")
        XCTAssertEqual(group.subtitle, "10 张")
    }

    // MARK: - 编解码

    func testReviewActionCodableRoundtrip() throws {
        let delete = ReviewAction.delete
        let data = try JSONEncoder().encode(delete)
        let decoded = try JSONDecoder().decode(ReviewAction.self, from: data)
        XCTAssertEqual(decoded, .delete)

        let keep = ReviewAction.keep
        let keepData = try JSONEncoder().encode(keep)
        XCTAssertEqual(try JSONDecoder().decode(ReviewAction.self, from: keepData), .keep)
    }

    func testPendingReviewCodableRoundtrip() throws {
        let original = PendingReview(id: "abc", groupID: "g1",
                                     action: .keep,
                                     createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(PendingReview.self, from: data)
        XCTAssertEqual(decoded.id, "abc")
        XCTAssertEqual(decoded.groupID, "g1")
        XCTAssertEqual(decoded.action, .keep)
        XCTAssertEqual(decoded.createdAt, original.createdAt)
    }
}
