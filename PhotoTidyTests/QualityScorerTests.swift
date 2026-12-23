import XCTest
@testable import PhotoTidy

/// 质量打分纯函数测试：覆盖分辨率、收藏加权、人脸加权、边界值。
final class QualityScorerTests: XCTestCase {

    func testHigherResolutionScoresHigher() {
        let low = QualityScorer.score(resolution: 1_000_000, isFavorite: false)
        let high = QualityScorer.score(resolution: 12_000_000, isFavorite: false)
        XCTAssertGreaterThan(high, low)
    }

    func testFavoriteDoublesScore() {
        let plain = QualityScorer.score(resolution: 4_000_000, isFavorite: false)
        let fav = QualityScorer.score(resolution: 4_000_000, isFavorite: true)
        XCTAssertEqual(fav, plain * 2.0, accuracy: 0.0001)
    }

    func testFaceCountIncreasesScore() {
        let noFace = QualityScorer.score(resolution: 4_000_000, isFavorite: false, faceCount: 0)
        let fourFaces = QualityScorer.score(resolution: 4_000_000, isFavorite: false, faceCount: 4)
        XCTAssertGreaterThan(fourFaces, noFace)
    }

    func testZeroResolutionScoresZero() {
        XCTAssertEqual(QualityScorer.score(resolution: 0, isFavorite: true), 0.0, accuracy: 0.0001)
    }

    func testScoreIsDeterministic() {
        let a = QualityScorer.score(resolution: 8_000_000, isFavorite: true, faceCount: 2)
        let b = QualityScorer.score(resolution: 8_000_000, isFavorite: true, faceCount: 2)
        XCTAssertEqual(a, b)
    }

    func testPickBestEmptyReturnsNil() {
        XCTAssertNil(QualityScorer.pickBest([]))
    }
}
