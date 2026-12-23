import Foundation

/// 质量打分：用于在相似/连拍组里自动推荐「最佳」候选。
/// v1 用分辨率 × 收藏加权 + 人脸数量加权；后续可替换为 Vision 清晰度/显著性打分。
enum QualityScorer {

    /// 纯函数版本（便于单元测试）：分辨率 × 收藏加权 × 人脸加权。
    static func score(resolution: Int, isFavorite: Bool, faceCount: Int = 0) -> Double {
        let favoriteWeight = isFavorite ? 2.0 : 1.0
        let faceBonus = 1.0 + Double(faceCount) * 0.05
        return Double(resolution) * favoriteWeight * faceBonus
    }

    static func score(_ item: PhotoItem, faceCount: Int = 0) -> Double {
        score(resolution: item.pixelWidth * item.pixelHeight,
              isFavorite: item.isFavorite,
              faceCount: faceCount)
    }

    /// 从一组中挑出得分最高的照片。
    static func pickBest(_ items: [PhotoItem]) -> PhotoItem? {
        items.max { score($0) < score($1) }
    }
}
