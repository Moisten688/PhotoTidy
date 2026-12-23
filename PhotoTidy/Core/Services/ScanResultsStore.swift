import Foundation

/// 可持久化的分组快照条目，避免退出重开后分组消失。
struct SavedGroup: Codable, Equatable, Sendable {
    let id: String
    let kind: String
    let title: String
    let subtitle: String
    let assetIDs: [String]

    init(from group: PhotoGroup) {
        self.id = group.id
        self.kind = group.kind.rawValue
        self.title = group.title
        self.subtitle = group.subtitle
        self.assetIDs = group.items.map(\.id)
    }

    func restore(using assetMap: [String: PhotoItem]) -> PhotoGroup? {
        guard let kindEnum = GroupKind(rawValue: kind) else { return nil }
        let items = assetIDs.compactMap { assetMap[$0] }
        guard !items.isEmpty else { return nil }

        let resolvedSubtitle: String
        if items.count == assetIDs.count {
            resolvedSubtitle = subtitle
        } else if id.hasPrefix("sim-video-") {
            resolvedSubtitle = "\(items.count) 段视频"
        } else {
            resolvedSubtitle = "\(items.count) 张"
        }

        return PhotoGroup(
            id: id,
            kind: kindEnum,
            title: title,
            subtitle: resolvedSubtitle,
            items: items
        )
    }
}

struct SavedScanSnapshot: Codable, Sendable {
    var hasScanned: Bool
    var selectedMode: String
    var locationGroups: [SavedGroup]
    var faceGroups: [SavedGroup]
    var burstGroups: [SavedGroup]
    var similarGroups: [SavedGroup]
    var similarVideoGroups: [SavedGroup]?
    var syncedGroupIDs: [String]
    var knownAssetIDs: [String]?

    init(
        hasScanned: Bool,
        selectedMode: String,
        locationGroups: [SavedGroup],
        faceGroups: [SavedGroup],
        burstGroups: [SavedGroup],
        similarGroups: [SavedGroup],
        similarVideoGroups: [SavedGroup]? = nil,
        syncedGroupIDs: [String],
        knownAssetIDs: [String]? = nil
    ) {
        self.hasScanned = hasScanned
        self.selectedMode = selectedMode
        self.locationGroups = locationGroups
        self.faceGroups = faceGroups
        self.burstGroups = burstGroups
        self.similarGroups = similarGroups
        self.similarVideoGroups = similarVideoGroups
        self.syncedGroupIDs = syncedGroupIDs
        self.knownAssetIDs = knownAssetIDs
    }
}

/// 分组结果持久化存储（Caches 目录 JSON）。
final class ScanResultsStore {
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.fileURL = dir.appendingPathComponent("phototidy_scan_snapshot_v1.json")
        }
    }

    func load() -> SavedScanSnapshot? {
        guard let data = try? Data(contentsOf: fileURL),
              let snapshot = try? JSONDecoder().decode(SavedScanSnapshot.self, from: data) else {
            return nil
        }
        return snapshot
    }

    func save(_ snapshot: SavedScanSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
