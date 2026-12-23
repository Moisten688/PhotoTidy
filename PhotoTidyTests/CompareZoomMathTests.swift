import XCTest
import UIKit
@testable import PhotoTidy

/// 对比页与全屏浏览页在缩放切图时保持相同缩放倍率与焦点位置的几何计算测试。
final class CompareZoomMathTests: XCTestCase {

    func testAspectFitAndMaxPanRespectImageProportions() {
        let container = CGSize(width: 360, height: 540)
        // 4:3 横图在 360x540 容器中适配为 360x270
        let landscape = CGSize(width: 4000, height: 3000)
        let fitted = CompareZoomMath.aspectFitSize(imageSize: landscape, in: container)
        XCTAssertEqual(fitted.width, 360, accuracy: 0.01)
        XCTAssertEqual(fitted.height, 270, accuracy: 0.01)

        // 1.5 倍放大时：横向超出 (540-360)/2 = 90，纵向 405 < 540 仍居中不能上下乱滑
        let max15 = CompareZoomMath.maxPanOffset(imageSize: landscape, in: container, scale: 1.5)
        XCTAssertEqual(max15.width, 90, accuracy: 0.01)
        XCTAssertEqual(max15.height, 0, accuracy: 0.01)

        // 2.5 倍放大时：横向 (900-360)/2 = 270，纵向 (675-540)/2 = 67.5
        let max25 = CompareZoomMath.maxPanOffset(imageSize: landscape, in: container, scale: 2.5)
        XCTAssertEqual(max25.width, 270, accuracy: 0.01)
        XCTAssertEqual(max25.height, 67.5, accuracy: 0.01)

        // 未知分辨率回退到容器比例
        let fallbackFit = CompareZoomMath.aspectFitSize(imageSize: .zero, in: container)
        XCTAssertEqual(fallbackFit, container)
    }

    func testDoubleTapCentersTappedSpotWithinLegalBounds() {
        let container = CGSize(width: 360, height: 540)
        let imageSize = CGSize(width: 4000, height: 3000)

        // 双击中心：无偏移
        let centerPan = CompareZoomMath.panOffsetForDoubleTap(
            at: CGPoint(x: 180, y: 270),
            in: container,
            imageSize: imageSize,
            targetScale: 2.5
        )
        XCTAssertEqual(centerPan.width, 0, accuracy: 0.01)
        XCTAssertEqual(centerPan.height, 0, accuracy: 0.01)

        // 双击左上区域：向右下方平移把左上细节带入视口，并严格限制在边沿内
        let cornerPan = CompareZoomMath.panOffsetForDoubleTap(
            at: CGPoint(x: 40, y: 150),
            in: container,
            imageSize: imageSize,
            targetScale: 2.5
        )
        XCTAssertGreaterThan(cornerPan.width, 0)
        XCTAssertLessThanOrEqual(cornerPan.width, 270)
        XCTAssertGreaterThan(cornerPan.height, 0)
        XCTAssertLessThanOrEqual(cornerPan.height, 67.5)
    }

    func testTransferredPanOffsetPreservesExactPositionForSameAspectPhotos() {
        let container = CGSize(width: 365, height: 550)
        let photoA = CGSize(width: 4032, height: 3024)
        let photoB = CGSize(width: 4032, height: 3024)
        let photoBScaled = CGSize(width: 2016, height: 1512)
        let panA = CGSize(width: -135, height: 42)
        let scale: CGFloat = 2.6

        let mappedSame = CompareZoomMath.transferredPanOffset(
            from: photoA,
            to: photoB,
            in: container,
            scale: scale,
            panOffset: panA
        )
        XCTAssertEqual(mappedSame.width, panA.width, accuracy: 0.01)
        XCTAssertEqual(mappedSame.height, panA.height, accuracy: 0.01)

        let mappedScaled = CompareZoomMath.transferredPanOffset(
            from: photoA,
            to: photoBScaled,
            in: container,
            scale: scale,
            panOffset: panA
        )
        XCTAssertEqual(mappedScaled.width, panA.width, accuracy: 0.01)
        XCTAssertEqual(mappedScaled.height, panA.height, accuracy: 0.01)
    }

    func testTransferredPanOffsetAdaptsAcrossDifferentAspectRatiosAndClamps() {
        let container = CGSize(width: 360, height: 540)
        let wide = CGSize(width: 4000, height: 3000)   // fit: 360 x 270
        let tall = CGSize(width: 2000, height: 4000)   // fit: 270 x 540
        let scale: CGFloat = 2.5

        // 从宽图右边缘切换至窄图，会保持右侧方向并安全裁剪到窄图允许的最大右移量 (270*2.5 - 360)/2 = 157.5
        let panWideEdge = CGSize(width: -270, height: -50)
        let mappedToTall = CompareZoomMath.transferredPanOffset(
            from: wide,
            to: tall,
            in: container,
            scale: scale,
            panOffset: panWideEdge
        )
        XCTAssertEqual(mappedToTall.width, -157.5, accuracy: 0.01)
        XCTAssertLessThan(mappedToTall.height, 0)

        // 缩放为 1.0 时始终归零
        let unzoomed = CompareZoomMath.transferredPanOffset(
            from: wide,
            to: wide,
            in: container,
            scale: 1.0,
            panOffset: panWideEdge
        )
        XCTAssertEqual(unzoomed, .zero)
    }

    func testScrollViewNormalizedFocusPointAndOffsetRoundtrip() {
        let scrollSize = CGSize(width: 393, height: 852)
        // 图宽 393, 高 295, 放大 2.5 倍 -> contentSize = (982.5, 737.5)
        let contentSize = CGSize(width: 982.5, height: 737.5)
        let inset = UIEdgeInsets(top: 57.25, left: 0, bottom: 57.25, right: 0)
        // 平移到右侧靠近顶部细节
        let originalOffset = CGPoint(x: 420, y: -57.25)

        let focus = CompareZoomMath.normalizedFocusPoint(
            contentOffset: originalOffset,
            scrollSize: scrollSize,
            contentSize: contentSize
        )
        XCTAssertGreaterThan(focus.x, 0.5)
        XCTAssertLessThan(focus.y, 0.55)

        let restored = CompareZoomMath.contentOffset(
            forNormalizedFocus: focus,
            scrollSize: scrollSize,
            contentSize: contentSize,
            contentInset: inset
        )
        XCTAssertEqual(restored.x, originalOffset.x, accuracy: 0.5)
        XCTAssertEqual(restored.y, originalOffset.y, accuracy: 0.5)
    }
}
