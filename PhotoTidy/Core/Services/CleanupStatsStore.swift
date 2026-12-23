import Foundation

/// 持久化记录用户通过「拾光」累计清理释放的手机存储空间与项目数，用于激发持续整理动力。
@MainActor
final class CleanupStatsStore: ObservableObject {
    @Published private(set) var totalSavedBytes: Int64
    @Published private(set) var totalDeletedCount: Int
    @Published private(set) var lastSavedBytes: Int64
    @Published private(set) var lastDeletedCount: Int

    private let defaults: UserDefaults
    private let keyPrefix: String

    private var savedBytesKey: String { "\(keyPrefix).totalSavedBytes" }
    private var deletedCountKey: String { "\(keyPrefix).totalDeletedCount" }

    init(defaults: UserDefaults = .standard, keyPrefix: String = "phototidy.cleanupStats.v1") {
        self.defaults = defaults
        self.keyPrefix = keyPrefix
        let bytes = (defaults.object(forKey: "\(keyPrefix).totalSavedBytes") as? NSNumber)?.int64Value ?? 0
        let count = defaults.integer(forKey: "\(keyPrefix).totalDeletedCount")
        self.totalSavedBytes = max(0, bytes)
        self.totalDeletedCount = max(0, count)
        self.lastSavedBytes = 0
        self.lastDeletedCount = 0
    }

    /// 记录一次成功删除释放的空间与条目数。
    func recordDeletion(bytes: Int64, count: Int) {
        guard count > 0 else { return }
        let safeBytes = max(0, bytes)
        totalSavedBytes += safeBytes
        totalDeletedCount += count
        lastSavedBytes = safeBytes
        lastDeletedCount = count
        persist()
    }

    /// 清除累计清理统计。
    func reset() {
        totalSavedBytes = 0
        totalDeletedCount = 0
        lastSavedBytes = 0
        lastDeletedCount = 0
        persist()
    }

    /// 格式化展示累计节省空间。
    var formattedTotalSaved: String {
        Self.formatBytes(totalSavedBytes)
    }

    /// 格式化最近一次删除释放的空间。
    var formattedLastSaved: String {
        Self.formatBytes(lastSavedBytes)
    }

    /// 估算相当于释放了多少张常规高清照片（按约 3.5 MB/张估算）。
    var equivalentPhotoCount: Int {
        guard totalSavedBytes > 0 else { return 0 }
        return max(1, Int((Double(totalSavedBytes) / 3_500_000.0).rounded()))
    }

    nonisolated static func formatBytes(_ bytes: Int64) -> String {
        let clamped = max(0, bytes)
        if clamped == 0 {
            return "0 MB"
        }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: clamped)
    }

    private func persist() {
        defaults.set(NSNumber(value: totalSavedBytes), forKey: savedBytesKey)
        defaults.set(totalDeletedCount, forKey: deletedCountKey)
    }
}
