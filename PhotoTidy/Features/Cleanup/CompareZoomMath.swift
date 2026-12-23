import Foundation
import CoreGraphics
import UIKit

/// 对比浏览时的缩放边界与焦点位置迁移计算（无状态纯数学工具，便于跨视图复用与单元测试）。
enum CompareZoomMath {
    /// 计算图片按 aspectFit 适配到容器中的显示尺寸；若图片尺寸未知则回退为容器尺寸。
    static func aspectFitSize(imageSize: CGSize, in containerSize: CGSize) -> CGSize {
        guard containerSize.width > 0, containerSize.height > 0 else { return .zero }
        guard imageSize.width > 0, imageSize.height > 0 else { return containerSize }
        let ratio = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        return CGSize(width: imageSize.width * ratio, height: imageSize.height * ratio)
    }

    /// 计算在给定缩放倍率下允许的最大水平/垂直平移量，避免拖出黑边或丢失画面。
    static func maxPanOffset(imageSize: CGSize, in containerSize: CGSize, scale: CGFloat) -> CGSize {
        guard scale > 1.0, containerSize.width > 0, containerSize.height > 0 else { return .zero }
        let fitted = aspectFitSize(imageSize: imageSize, in: containerSize)
        return CGSize(
            width: max(0, (fitted.width * scale - containerSize.width) / 2),
            height: max(0, (fitted.height * scale - containerSize.height) / 2)
        )
    }

    /// 将平移偏移量裁剪到合法展示范围内。
    static func clampedPanOffset(
        _ offset: CGSize,
        imageSize: CGSize,
        in containerSize: CGSize,
        scale: CGFloat
    ) -> CGSize {
        let limit = maxPanOffset(imageSize: imageSize, in: containerSize, scale: scale)
        return CGSize(
            width: min(max(offset.width, -limit.width), limit.width),
            height: min(max(offset.height, -limit.height), limit.height)
        )
    }

    /// 双击容器内任意位置放大时，计算将该细节位置拉至视口中心的目标平移量。
    static func panOffsetForDoubleTap(
        at tapLocation: CGPoint,
        in containerSize: CGSize,
        imageSize: CGSize,
        targetScale: CGFloat
    ) -> CGSize {
        let dx = tapLocation.x - containerSize.width / 2
        let dy = tapLocation.y - containerSize.height / 2
        let raw = CGSize(width: -dx * targetScale, height: -dy * targetScale)
        return clampedPanOffset(raw, imageSize: imageSize, in: containerSize, scale: targetScale)
    }

    /// 从一张照片切换到另一张照片时，在相同缩放倍率下保持相同的细节相对位置。
    /// 若两张照片宽高比一致，则返回与原平移完全一致的结果；若宽高比不同则按归一化焦点映射并裁剪到新图边界内。
    static func transferredPanOffset(
        from sourceImageSize: CGSize,
        to targetImageSize: CGSize,
        in containerSize: CGSize,
        scale: CGFloat,
        panOffset: CGSize
    ) -> CGSize {
        guard scale > 1.01, containerSize.width > 0, containerSize.height > 0 else { return .zero }
        let sourceFitted = aspectFitSize(imageSize: sourceImageSize, in: containerSize)
        let targetFitted = aspectFitSize(imageSize: targetImageSize, in: containerSize)

        let normX = (-panOffset.width / scale) / max(1, sourceFitted.width)
        let normY = (-panOffset.height / scale) / max(1, sourceFitted.height)

        let rawTarget = CGSize(
            width: -normX * scale * targetFitted.width,
            height: -normY * scale * targetFitted.height
        )
        return clampedPanOffset(rawTarget, imageSize: targetImageSize, in: containerSize, scale: scale)
    }

    /// 从 UIScrollView 的 contentOffset 计算当前视口中心在图片内容中的归一化位置 [0, 1] x [0, 1]。
    static func normalizedFocusPoint(
        contentOffset: CGPoint,
        scrollSize: CGSize,
        contentSize: CGSize
    ) -> CGPoint {
        guard contentSize.width > 0, contentSize.height > 0 else {
            return CGPoint(x: 0.5, y: 0.5)
        }
        let centerX = contentOffset.x + scrollSize.width / 2
        let centerY = contentOffset.y + scrollSize.height / 2
        return CGPoint(
            x: min(max(centerX / contentSize.width, 0), 1),
            y: min(max(centerY / contentSize.height, 0), 1)
        )
    }

    /// 将归一化焦点 [0, 1] x [0, 1] 还原为 UIScrollView 合法范围内的 contentOffset。
    static func contentOffset(
        forNormalizedFocus focus: CGPoint,
        scrollSize: CGSize,
        contentSize: CGSize,
        contentInset: UIEdgeInsets
    ) -> CGPoint {
        let minX = -contentInset.left
        let maxX = max(minX, contentSize.width - scrollSize.width + contentInset.right)
        let minY = -contentInset.top
        let maxY = max(minY, contentSize.height - scrollSize.height + contentInset.bottom)

        let rawX = focus.x * contentSize.width - scrollSize.width / 2
        let rawY = focus.y * contentSize.height - scrollSize.height / 2
        return CGPoint(
            x: min(max(rawX, minX), maxX),
            y: min(max(rawY, minY), maxY)
        )
    }
}
