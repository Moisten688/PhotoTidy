import XCTest
import Vision
@testable import PhotoTidy

/// 人物识别与分享负载单元测试：面部几何距离、人物命名持久化、分享临时文件清理。
final class FaceGroupingTests: XCTestCase {

    func testGeometryDistanceIdenticalVsDifferent() {
        let a: [Float] = [0.6, 1.2, 0.6, 0.8, 0.35, 0.45, 0.85]
        let same: [Float] = [0.61, 1.19, 0.6, 0.81, 0.35, 0.45, 0.85]
        let diff: [Float] = [1.1, 1.9, 0.9, 1.3, 0.6, 0.32, 0.65]

        XCTAssertLessThan(FaceGroupingService.geometryDistance(a, same), 0.02)
        XCTAssertGreaterThan(FaceGroupingService.geometryDistance(a, diff), 0.25)
    }

    func testPersonNameStorePersistenceAndClear() {
        let suite = "PersonNameStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PersonNameStore(defaults: defaults)
        XCTAssertNil(store.name(for: "person-1"))

        store.setName("  妈妈  ", for: "person-1")
        XCTAssertEqual(store.name(for: "person-1"), "妈妈")

        let reloaded = PersonNameStore(defaults: defaults)
        XCTAssertEqual(reloaded.name(for: "person-1"), "妈妈")

        reloaded.setName("   ", for: "person-1")
        XCTAssertNil(reloaded.name(for: "person-1"))
    }

    func testSharePayloadCleanupRemovesTempDirectory() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SharePayloadTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("photo_1.jpg")
        try Data("test".utf8).write(to: file)

        let payload = SharePayload(items: [file], tempDirectory: dir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        payload.cleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }
}
