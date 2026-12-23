import SwiftUI
import Photos

/// 待清理页（Apple Studio 风格）：
/// 1. 相似照片（含连拍）与相似视频彻底分栏清理，各自预估可释放存储并支持一键留最佳
/// 2. 任何「删除」点击均直接移入系统「最近删除」（仅弹一次系统确认）并实时累计节省空间
struct ReviewView: View {
    @ObservedObject var vm: AppViewModel
    @EnvironmentObject var reviewStore: ReviewStore

    @State private var applying = false
    @State private var toast: String?
    @State private var detailRequest: DetailRequest?
    @State private var estimatedPhotoBytes: Int64 = 0
    @State private var estimatedVideoBytes: Int64 = 0
    @State private var isMergingSimilar = false
    @State private var mergeSelectedIDs: Set<String> = []
    @State private var mergeSelectionOrder: [String] = []
    @State private var mergeScrollTargetID: String?
    @State private var activeCompareGroup: PhotoGroup?
    @State private var justLongPressedGroupID: String?

    private struct DetailRequest: Identifiable, Hashable {
        let id: String
        let items: [PhotoItem]
    }

    private var photoCandidateGroups: [PhotoGroup] {
        vm.similarityService.burstGroups + vm.similarityService.similarGroups
    }

    private var videoCandidateGroups: [PhotoGroup] {
        vm.similarityService.similarVideoGroups
    }

    private var redundantPhotoIDs: [String] {
        Self.redundantIDs(in: photoCandidateGroups)
    }

    private var redundantVideoIDs: [String] {
        Self.redundantIDs(in: videoCandidateGroups)
    }

    private var hasAnyCandidates: Bool {
        !photoCandidateGroups.isEmpty || !videoCandidateGroups.isEmpty
    }

    private var deleteItems: [PendingReview] { reviewStore.pending.filter { $0.action == .delete } }
    private var keepItems: [PendingReview]   { reviewStore.pending.filter { $0.action == .keep } }

    var body: some View {
        NavigationStack {
            Group {
                if reviewStore.pending.isEmpty && !hasAnyCandidates {
                    emptyState
                } else {
                    scrollContent
                }
            }
            .navigationTitle("待清理")
            .navigationBarTitleDisplayMode(.large)
            .background(Color(.systemGroupedBackground))
            .toolbar {
                if !reviewStore.pending.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("清空标记") { reviewStore.clearAll() }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if isMergingSimilar {
                    MergeSelectionBottomBar(
                        selectedCount: mergeSelectedIDs.count,
                        onCancel: {
                            withAnimation {
                                isMergingSimilar = false
                                mergeSelectedIDs.removeAll()
                                mergeSelectionOrder.removeAll()
                            }
                        },
                        onMerge: {
                            let count = mergeSelectedIDs.count
                            let ordered = SimilarityService.preferredMergeOrder(
                                groups: vm.similarityService.similarGroups,
                                selectionOrder: mergeSelectionOrder,
                                selectedIDs: mergeSelectedIDs
                            )
                            let primaryIdx = vm.similarityService.similarGroups.firstIndex { $0.id == ordered.first }
                            let earliestIdx = vm.similarityService.similarGroups.firstIndex { mergeSelectedIDs.contains($0.id) }
                            let removedAbove = (primaryIdx ?? 0) > (earliestIdx ?? 0)
                            let merged = withAnimation(.spring(response: 0.25)) {
                                vm.mergeSimilarPhotoGroups(orderedIDs: ordered)
                            }
                            if let merged {
                                withAnimation(.spring(response: 0.25)) {
                                    isMergingSimilar = false
                                    mergeSelectedIDs.removeAll()
                                    mergeSelectionOrder.removeAll()
                                }
                                if removedAbove {
                                    mergeScrollTargetID = merged.id
                                }
                                showToast("已将 \(count) 组相似照片合并为「\(merged.title)」（共 \(merged.items.count) 张）")
                            }
                        }
                    )
                } else if reviewStore.deleteCount > 0 {
                    bottomBar
                }
            }
            .navigationDestination(item: $activeCompareGroup) { g in
                CompareView(group: g, vm: vm)
            }
            .onChange(of: vm.similarityService.similarGroups.count) { _, newCount in
                if newCount < 2 && isMergingSimilar {
                    isMergingSimilar = false
                    mergeSelectedIDs.removeAll()
                    mergeSelectionOrder.removeAll()
                }
            }
            .overlay(alignment: .top) {
                if let toast {
                    FloatingToastPill(text: toast)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .task {
                if !vm.library.hasLoadedOnce {
                    await vm.library.refreshAssetsAsync()
                }
            }
            .task(id: redundantPhotoIDs) {
                estimatedPhotoBytes = redundantPhotoIDs.isEmpty
                    ? 0
                    : await vm.estimateStorageBytes(forIDs: redundantPhotoIDs, preferMetadataOnly: true)
            }
            .task(id: redundantVideoIDs) {
                estimatedVideoBytes = redundantVideoIDs.isEmpty
                    ? 0
                    : await vm.estimateStorageBytes(forIDs: redundantVideoIDs, preferMetadataOnly: true)
            }
            .navigationDestination(item: $detailRequest) { req in
                PhotoDetailView(
                    items: req.items,
                    initialID: req.id,
                    library: vm.library,
                    preserveZoomWhenSwitching: true
                ) { deletedID in
                    await vm.deleteAssetsNow([deletedID])
                }
            }
        }
    }

    // MARK: - 空状态

    private var emptyState: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.12))
                    .frame(width: 84, height: 84)
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.green)
            }

            VStack(spacing: 6) {
                Text("相册很整洁")
                    .font(.title3.weight(.bold))
                Text("在「图库」运行「相似照片」或「相似视频」查找后，\n待精简的重复项会自动汇集于此。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }

            if vm.cleanupStats.totalSavedBytes > 0 {
                savedSpaceHeroCard
                    .padding(.top, 8)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 累计节省空间卡片

    private var savedSpaceHeroCard: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text("累计已为手机节省")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(vm.cleanupStats.formattedTotalSaved)
                        .font(.system(.title, design: .rounded).weight(.bold).monospacedDigit())
                        .foregroundStyle(.primary)
                    if vm.cleanupStats.totalSavedBytes > 0 {
                        Text("· \(vm.cleanupStats.totalDeletedCount) 项")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.green)
                    }
                }

                if vm.cleanupStats.totalSavedBytes > 0 {
                    Text("相当于腾出约 \(vm.cleanupStats.equivalentPhotoCount) 张高清照片存储空间")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("删去多余重复照片或视频，空间收益将在这里累计显示")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.14))
                    .frame(width: 52, height: 52)
                Image(systemName: "externaldrive.fill.badge.checkmark")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.green)
            }
        }
        .padding(16)
        .studioCard(cornerRadius: 20)
    }

    // MARK: - 主体滚动列表

    private var scrollContent: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    savedSpaceHeroCard

                    if !photoCandidateGroups.isEmpty {
                        candidateSection(
                            title: "相似照片与连拍",
                            icon: "photo.on.rectangle.angled",
                            accent: .blue,
                            groups: photoCandidateGroups,
                            redundantIDs: redundantPhotoIDs,
                            estimatedBytes: estimatedPhotoBytes,
                            isVideo: false
                        )
                    }

                    if !videoCandidateGroups.isEmpty {
                        candidateSection(
                            title: "相似视频",
                            icon: "video.fill",
                            accent: .cyan,
                            groups: videoCandidateGroups,
                            redundantIDs: redundantVideoIDs,
                            estimatedBytes: estimatedVideoBytes,
                            isVideo: true
                        )
                    }

                    if !deleteItems.isEmpty {
                        pendingSection(
                            title: "待删暂存（\(deleteItems.count)）",
                            icon: "trash",
                            accent: .red,
                            entries: deleteItems
                        )
                    }

                    if !keepItems.isEmpty {
                        pendingSection(
                            title: "已标记保留（\(keepItems.count)）",
                            icon: "checkmark.circle",
                            accent: .green,
                            entries: keepItems
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .onChange(of: mergeScrollTargetID) { _, targetID in
                guard let targetID else { return }
                mergeScrollTargetID = nil
                DispatchQueue.main.async {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        scrollProxy.scrollTo(targetID, anchor: .center)
                    }
                }
            }
        }
    }

    // MARK: - 独立照片/视频清理区

    private func candidateSection(
        title: String,
        icon: String,
        accent: Color,
        groups: [PhotoGroup],
        redundantIDs: [String],
        estimatedBytes: Int64,
        isVideo: Bool
    ) -> some View {
        let unit = isVideo ? "段" : "张"
        return VStack(alignment: .leading, spacing: 12) {
            EditorialSectionHeader(
                title,
                subtitle: "\(groups.count) 组",
                icon: icon,
                accent: accent
            ) {
                if !isVideo && vm.similarityService.similarGroups.count >= 2 {
                    Button {
                        withAnimation(.spring(response: 0.25)) {
                            isMergingSimilar.toggle()
                            if !isMergingSimilar {
                                mergeSelectedIDs.removeAll()
                                mergeSelectionOrder.removeAll()
                            }
                        }
                    } label: {
                        Label(
                            isMergingSimilar ? "取消合并" : "合并分组",
                            systemImage: isMergingSimilar ? "xmark" : "arrow.triangle.merge"
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isMergingSimilar ? Color.secondary : Color.blue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            (isMergingSimilar ? Color(.tertiarySystemFill) : Color.blue.opacity(0.12)),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // 一键精简汇总卡
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("保留每组最佳，可删除 \(redundantIDs.count) \(unit)")
                        .font(.subheadline.weight(.semibold))
                    if estimatedBytes > 0 {
                        Text("预计可立即释放 \(CleanupStatsStore.formatBytes(estimatedBytes))")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(accent)
                    } else {
                        Text("建议保留清晰度或分辨率最高的 1 \(unit)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Button(role: .destructive) {
                    Task { await deleteRedundantNow(redundantIDs, unit: unit) }
                } label: {
                    Text("一键清理")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.red, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(redundantIDs.isEmpty || applying)
            }
            .padding(14)
            .studioCard(cornerRadius: 18)

            ForEach(groups) { g in
                candidateCard(g, isVideo: isVideo, accent: accent)
                    .id(g.id)
            }
        }
    }

    private func candidateCard(_ g: PhotoGroup, isVideo: Bool, accent: Color) -> some View {
        let unit = isVideo ? "段" : "张"
        let keptInGroup = g.items.filter { reviewStore.action(for: $0.id) == .keep }.count
        let isSimilarPhotoGroup = !isVideo && vm.similarityService.similarGroups.contains(where: { $0.id == g.id })
        let canMerge = isSimilarPhotoGroup && vm.similarityService.similarGroups.count >= 2
        let isSelectingForMerge = isMergingSimilar && canMerge
        let isSelected = mergeSelectedIDs.contains(g.id)

        return VStack(spacing: 0) {
            CollagePreviewStrip(
                items: g.items,
                library: vm.library,
                showVideoBadges: isVideo,
                maxItems: isVideo ? 2 : 3
            )
            .frame(height: isVideo ? 116 : 98)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture {
                handleCandidateTap(g, canMerge: canMerge)
            }
            .onLongPressGesture(minimumDuration: 0.35, maximumDistance: 14) {
                if canMerge {
                    startMergeSelection(with: g.id)
                }
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(g.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text(g.subtitle)
                        if keptInGroup > 0 {
                            Text("· 已留 \(keptInGroup) \(unit)")
                                .foregroundStyle(.green)
                        } else if !isSelectingForMerge {
                            Text(canMerge ? "· 点封面对比或长按多选合并" : "· 点封面放大对比")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    handleCandidateTap(g, canMerge: canMerge)
                }
                .onLongPressGesture(minimumDuration: 0.35, maximumDistance: 14) {
                    if canMerge {
                        startMergeSelection(with: g.id)
                    }
                }

                if isSelectingForMerge {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? .blue : .secondary)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            toggleMergeSelection(g.id)
                        }
                } else {
                    if let best = QualityScorer.pickBest(g.items), g.items.count >= 2 {
                        Button {
                            let ids = g.items.filter { $0.id != best.id }.map(\.id)
                            Task {
                                if await vm.deleteAssetsNow(ids) {
                                    showToast("已留最佳并删除 \(ids.count) \(unit)，省下 \(vm.cleanupStats.formattedLastSaved)")
                                }
                            }
                        } label: {
                            Text("留最佳")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(accent)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(accent.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Menu {
                        if canMerge {
                            Button {
                                startMergeSelection(with: g.id)
                            } label: {
                                Label("选中并合并分组", systemImage: "arrow.triangle.merge")
                            }
                        }
                        Button {
                            vm.dissolveGroup(g.id)
                            showToast("已取消「\(g.title)」分组（文件保留在图库）")
                        } label: {
                            Label("取消本分组（保留文件）", systemImage: "folder.badge.minus")
                        }
                        Button(role: .destructive) {
                            let ids = g.items.map(\.id)
                            Task {
                                if await vm.deleteAssetsNow(ids) {
                                    showToast("已删除「\(g.title)」全部 \(ids.count) \(unit)，节省 \(vm.cleanupStats.formattedLastSaved)")
                                }
                            }
                        } label: {
                            Label("删除本组全部", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
        }
        .opacity(!isVideo && isMergingSimilar && !isSimilarPhotoGroup ? 0.45 : 1.0)
        .allowsHitTesting(!(!isVideo && isMergingSimilar && !isSimilarPhotoGroup))
        .studioCard(cornerRadius: 18)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(isSelected ? Color.blue : Color.clear, lineWidth: isSelected ? 2.2 : 0)
        )
    }

    private func handleCandidateTap(_ g: PhotoGroup, canMerge: Bool) {
        if justLongPressedGroupID == g.id {
            justLongPressedGroupID = nil
            return
        }
        if isMergingSimilar && canMerge {
            toggleMergeSelection(g.id)
        } else if !isMergingSimilar {
            activeCompareGroup = g
        }
    }

    private func startMergeSelection(with groupID: String) {
        guard vm.similarityService.similarGroups.count >= 2 else { return }
        StudioHaptics.longPressSelected()
        justLongPressedGroupID = groupID
        withAnimation(.spring(response: 0.25)) {
            isMergingSimilar = true
            mergeSelectedIDs.insert(groupID)
            if !mergeSelectionOrder.contains(groupID) {
                mergeSelectionOrder.append(groupID)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if justLongPressedGroupID == groupID {
                justLongPressedGroupID = nil
            }
        }
    }

    private func toggleMergeSelection(_ groupID: String) {
        StudioHaptics.tapToggled()
        withAnimation(.spring(response: 0.2)) {
            if mergeSelectedIDs.contains(groupID) {
                mergeSelectedIDs.remove(groupID)
                mergeSelectionOrder.removeAll { $0 == groupID }
            } else {
                mergeSelectedIDs.insert(groupID)
                mergeSelectionOrder.append(groupID)
            }
        }
    }

    // MARK: - 手动待删 / 已保留暂存区

    private func pendingSection(
        title: String,
        icon: String,
        accent: Color,
        entries: [PendingReview]
    ) -> some View {
        let idSet = Set(entries.map(\.id))
        var itemByID: [String: PhotoItem] = [:]
        itemByID.reserveCapacity(idSet.count)
        for asset in vm.library.allAssets where idSet.contains(asset.id) {
            itemByID[asset.id] = asset
            if itemByID.count == idSet.count { break }
        }
        let groupPool = entries.compactMap { itemByID[$0.id] }
        return VStack(alignment: .leading, spacing: 10) {
            EditorialSectionHeader(title, icon: icon, accent: accent)

            ForEach(entries) { r in
                pendingCard(r, item: itemByID[r.id], pool: groupPool)
            }
        }
    }

    private func pendingCard(_ r: PendingReview, item: PhotoItem?, pool: [PhotoItem]) -> some View {
        HStack(spacing: 12) {
            if let item {
                Button {
                    detailRequest = DetailRequest(id: item.id, items: pool.isEmpty ? [item] : pool)
                } label: {
                    HStack(spacing: 12) {
                        PhotoThumb(item: item, library: vm.library)
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.action == .delete ? "待删除" : "已保留")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(item.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "未知时间")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(.tertiarySystemFill))
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.action == .delete ? "待删除" : "已保留")
                        .font(.subheadline.weight(.semibold))
                    Text("未知时间")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button("撤销") { reviewStore.undo(r.id) }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Color(.tertiarySystemFill), in: Capsule())
                .foregroundStyle(.primary)
                .buttonStyle(.plain)

            Button(role: .destructive) {
                Task {
                    if await vm.deleteAssetsNow([r.id]) {
                        showToast("已删除原文件")
                    }
                }
            } label: {
                Text("删除")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .foregroundStyle(.white)
                    .background(Color.red, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .studioCard(cornerRadius: 16)
    }

    private var bottomBar: some View {
        Button(role: .destructive) {
            Task { await apply() }
        } label: {
            if applying {
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            } else {
                Text("立即删除全部 \(reviewStore.deleteCount) 项待删")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
        }
        .background(Color.red, in: Capsule())
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .disabled(reviewStore.deleteCount == 0 || applying)
    }

    // MARK: - Helpers

    private static func redundantIDs(in groups: [PhotoGroup]) -> [String] {
        var ids: [String] = []
        var seen = Set<String>()
        for g in groups {
            guard let best = QualityScorer.pickBest(g.items) else { continue }
            for item in g.items where item.id != best.id {
                if seen.insert(item.id).inserted {
                    ids.append(item.id)
                }
            }
        }
        return ids
    }

    private func find(_ id: String) -> PhotoItem? {
        vm.library.allAssets.first { $0.id == id }
    }

    private func deleteRedundantNow(_ ids: [String], unit: String) async {
        guard !ids.isEmpty else { return }
        applying = true
        defer { applying = false }
        if await vm.deleteAssetsNow(ids) {
            showToast("已清理 \(ids.count) \(unit)重复项，节省 \(vm.cleanupStats.formattedLastSaved)")
        }
    }

    private func apply() async {
        applying = true
        defer { applying = false }
        if await vm.applyDeletions() {
            showToast("已清理并移入最近删除，节省 \(vm.cleanupStats.formattedLastSaved)")
        }
    }

    private func showToast(_ text: String) {
        withAnimation { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if toast == text {
                withAnimation { toast = nil }
            }
        }
    }
}
