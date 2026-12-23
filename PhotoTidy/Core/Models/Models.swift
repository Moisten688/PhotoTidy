import Foundation
import Photos
import CoreLocation

// MARK: - 分组类型

enum GroupKind: String, CaseIterable, Identifiable {
    case location, people, burst, similar

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .location: return "地点"
        case .people:   return "人物"
        case .burst:    return "连拍"
        case .similar:  return "相似照片"
        }
    }

    var systemImage: String {
        switch self {
        case .location: return "mappin.and.ellipse"
        case .people:   return "person.2"
        case .burst:    return "square.stack.3d.up"
        case .similar:  return "rectangle.on.rectangle"
        }
    }
}

// MARK: - 照片条目

/// 图库中的单张照片/视频的轻量封装，围绕 PHAsset 派生只读属性。
struct PhotoItem: Identifiable, Equatable, Hashable {
    let id: String               // PHAsset.localIdentifier
    let asset: PHAsset

    var location: CLLocation?   { asset.location }
    var creationDate: Date?     { asset.creationDate }
    var mediaType: PHAssetMediaType { asset.mediaType }
    var isFavorite: Bool        { asset.isFavorite }
    var burstIdentifier: String? { asset.burstIdentifier }
    var pixelWidth: Int         { asset.pixelWidth }
    var pixelHeight: Int        { asset.pixelHeight }
    var duration: TimeInterval  { asset.duration }
    var isPhoto: Bool           { asset.mediaType == .image }

    static func == (lhs: PhotoItem, rhs: PhotoItem) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - 分组

/// 一次整理产生的「一组照片」，对应一个待生成相簿或一个待挑选分组。
struct PhotoGroup: Identifiable, Equatable, Hashable {
    let id: String
    let kind: GroupKind
    let title: String
    let subtitle: String
    var items: [PhotoItem]

    var cover: PhotoItem? { items.first }
}

// MARK: - 待处理队列（防误删核心）

enum ReviewAction: String, Codable {
    case keep
    case delete
}

/// 一次「保留/删除」的标记，先入队、确认后才真正删除。
struct PendingReview: Codable, Identifiable {
    let id: String            // photo localIdentifier
    let groupID: String
    let action: ReviewAction
    let createdAt: Date
}
