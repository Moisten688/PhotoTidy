import Foundation

/// 待处理队列（防误删核心）。
/// 所有「删除/保留」标记先落盘到这里，用户在「待清理」页确认后才真正删除。
final class ReviewStore: ObservableObject {
    @Published private(set) var pending: [PendingReview] = []

    private let key = "phototidy.review.pending.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    func mark(_ itemID: String, groupID: String, action: ReviewAction) {
        if let idx = pending.firstIndex(where: { $0.id == itemID }) {
            let old = pending[idx]
            pending[idx] = PendingReview(id: itemID, groupID: groupID, action: action, createdAt: old.createdAt)
        } else {
            pending.append(PendingReview(id: itemID, groupID: groupID, action: action, createdAt: Date()))
        }
        save()
    }

    func action(for itemID: String) -> ReviewAction? {
        pending.first { $0.id == itemID }?.action
    }

    func undo(_ itemID: String) {
        pending.removeAll { $0.id == itemID }
        save()
    }

    func removeIDs(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        pending.removeAll { ids.contains($0.id) }
        save()
    }

    func reassignGroupIDs(from oldIDs: Set<String>, to newGroupID: String) {
        guard !oldIDs.isEmpty else { return }
        var changed = false
        pending = pending.map { entry in
            guard oldIDs.contains(entry.groupID) else { return entry }
            changed = true
            return PendingReview(id: entry.id, groupID: newGroupID, action: entry.action, createdAt: entry.createdAt)
        }
        if changed {
            save()
        }
    }

    func clearAll() {
        pending.removeAll()
        save()
    }

    var deleteIDs: [String] { pending.filter { $0.action == .delete }.map(\.id) }
    var keepIDs: [String]   { pending.filter { $0.action == .keep }.map(\.id) }
    var deleteCount: Int    { deleteIDs.count }
    var keepCount: Int      { keepIDs.count }

    private func save() {
        if let data = try? JSONEncoder().encode(pending) {
            defaults.set(data, forKey: key)
        }
    }

    private func load() {
        guard let data = defaults.data(forKey: key),
              let arr = try? JSONDecoder().decode([PendingReview].self, from: data) else { return }
        pending = arr
    }
}
