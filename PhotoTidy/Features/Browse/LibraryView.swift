import SwiftUI
import Photos

/// 图库页（Apple Photos 风格）：
/// - 优雅的顶部智能整理工作台（模式滑块 + 渐变主按钮 + 实时进度条）
/// - 无边框高密度 4 列照片/视频网格，点击原生级左右滑动浏览，支持多选删除/保存系统相簿
private final class ScrollPreheatCoordinator {
    private var cachedCount = -1
    private var cachedFirstID: String?
    private var indexByID: [String: Int] = [:]
    private var lastPreheatIndex = -100
    private var lastPreheatTime: CFAbsoluteTime = 0

    func preheatIfNeeded(for itemID: String, in assets: [PhotoItem], library: PhotoLibraryService) {
        let count = assets.count
        let firstID = assets.first?.id
        if count != cachedCount || firstID != cachedFirstID {
            var map: [String: Int] = [:]
            map.reserveCapacity(count)
            for (idx, item) in assets.enumerated() {
                map[item.id] = idx
            }
            indexByID = map
            cachedCount = count
            cachedFirstID = firstID
            lastPreheatIndex = -100
        }
        guard let idx = indexByID[itemID] else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard abs(idx - lastPreheatIndex) >= 12 || (now - lastPreheatTime) >= 0.35 else { return }
        lastPreheatIndex = idx
        lastPreheatTime = now
        let start = max(0, idx - 4)
        let end = min(count, idx + 28)
        guard start < end else { return }
        let slice = assets[start..<end].map(\.asset)
        library.preheatThumbnails(for: slice, targetSize: PhotoThumb.thumbPixelSize)
    }
}

private struct LibraryGridCell: View, Equatable {
    let item: PhotoItem
    let library: PhotoLibraryService
    let isSelecting: Bool
    let isSelected: Bool
    let onTap: () -> Void
    let onShare: () -> Void
    let onQueueDelete: () -> Void
    let onDeleteNow: () -> Void
    let onAppearCell: () -> Void

    static func == (lhs: LibraryGridCell, rhs: LibraryGridCell) -> Bool {
        lhs.item.id == rhs.item.id &&
        lhs.item.duration == rhs.item.duration &&
        lhs.item.mediaType == rhs.item.mediaType &&
        lhs.isSelecting == rhs.isSelecting &&
        lhs.isSelected == rhs.isSelected
    }

    var body: some View {
        let cellButton = Button(action: onTap) {
            PhotoThumb(item: item, library: library)
                .overlay(alignment: .topTrailing) {
                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isSelected ? .white : .white.opacity(0.9),
                                             isSelected ? .blue : .black.opacity(0.35))
                            .padding(5)
                    }
                }
                .overlay {
                    if isSelecting && isSelected {
                        Color.blue.opacity(0.2)
                    }
                }
        }
        .buttonStyle(.plain)
        .onAppear(perform: onAppearCell)

        if isSelecting {
            cellButton
        } else {
            cellButton.contextMenu {
                Button(action: onShare) {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
                Button(action: onQueueDelete) {
                    Label("加入待清理", systemImage: "checklist")
                }
                Button(role: .destructive, action: onDeleteNow) {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }
}

struct LibraryView: View {
    @ObservedObject var vm: AppViewModel
    @ObservedObject var library: PhotoLibraryService
    @Environment(\.scenePhase) private var scenePhase
    var onOpenGroups: (() -> Void)?

    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var showAlbumPrompt = false
    @State private var customAlbumTitle = ""
    @State private var feedbackMessage: String?
    @State private var sharePayload: SharePayload?
    @State private var preparingShare = false
    @State private var selectedDetailID: String?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 4)
    private let preheatCoordinator = ScrollPreheatCoordinator()

    init(vm: AppViewModel, onOpenGroups: (() -> Void)? = nil) {
        self.vm = vm
        self._library = ObservedObject(wrappedValue: vm.library)
        self.onOpenGroups = onOpenGroups
    }

    private var photoCount: Int { library.allAssets.filter(\.isPhoto).count }
    private var videoCount: Int { library.allAssets.count - photoCount }

    var body: some View {
        NavigationStack {
            Group {
                if library.isAuthorized {
                    contentArea
                } else {
                    PermissionView(status: library.authorizationStatus) {
                        Task { await library.requestAuthorization() }
                    }
                }
            }
            .navigationTitle("图库")
            .navigationBarTitleDisplayMode(.large)
            .background(Color(.systemGroupedBackground))
            .navigationDestination(item: $selectedDetailID) { detailID in
                PhotoDetailView(items: library.allAssets, initialID: detailID, library: library) { deletedID in
                    await vm.deleteAssetsNow([deletedID])
                }
            }
            .toolbar {
                if library.isAuthorized && !library.allAssets.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                isSelecting.toggle()
                                if !isSelecting { selectedIDs.removeAll() }
                            }
                        } label: {
                            Text(isSelecting ? "完成" : "选择")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 13)
                                .padding(.vertical, 6)
                                .background(
                                    isSelecting ? Color.blue : Color(.tertiarySystemFill),
                                    in: Capsule()
                                )
                                .foregroundStyle(isSelecting ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if isSelecting {
                    floatingSelectionBar
                }
            }
            .overlay(alignment: .top) {
                if let msg = feedbackMessage {
                    FloatingToastPill(text: msg)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .alert("保存到 iOS 系统相簿", isPresented: $showAlbumPrompt) {
                TextField("相簿名称（如：精选照片）", text: $customAlbumTitle)
                Button("保存") {
                    let title = customAlbumTitle
                    let ids = Array(selectedIDs)
                    Task {
                        if let added = await vm.saveAssetsToCustomAlbum(title: title, assetIDs: ids) {
                            selectedIDs.removeAll()
                            isSelecting = false
                            showToast("已写入系统相簿「\(title)」(\(added) 项)")
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将在 iOS 原生「照片」App 中创建或追加到该相簿。")
            }
            .sheet(item: $sharePayload) { payload in
                ShareSheet(payload: payload)
            }
            .task {
                if library.isAuthorized && !library.hasLoadedOnce {
                    await library.refreshAssetsAsync()
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active && library.isAuthorized {
                    Task { await library.refreshAssetsAsync() }
                }
            }
        }
    }

    // MARK: - 主体区域

    @ViewBuilder
    private var contentArea: some View {
        if !library.hasLoadedOnce && library.allAssets.isEmpty {
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                Text("正在加载照片与视频…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if library.allAssets.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary.opacity(0.6))
                Text("相册中暂无照片或视频")
                    .font(.headline)
                Button("刷新") {
                    Task { await library.refreshAssetsAsync() }
                }
                .buttonStyle(.bordered)
                .clipShape(Capsule())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            photoGrid
        }
    }

    // MARK: - 顶部智能整理工作台

    private var smartWorkbenchCard: some View {
        VStack(spacing: 11) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(library.allAssets.count) 个项目")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                    if videoCount > 0 {
                        Text("\(photoCount) 照片 · \(videoCount) 视频")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if vm.cleanupStats.totalSavedBytes > 0 {
                    Label("已省 \(vm.cleanupStats.formattedTotalSaved)", systemImage: "leaf.fill")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.green)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.green.opacity(0.12), in: Capsule())
                }

                if vm.hasScanned, let onOpenGroups {
                    Button(action: onOpenGroups) {
                        HStack(spacing: 3) {
                            Text("分组")
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.blue.opacity(0.1), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if vm.isAutoGrouping {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("检测到新增媒体，正在自动归入现有分组…")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.blue)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else if let autoMsg = vm.autoGroupingMessage {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.blue)
                    Text(autoMsg)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.blue)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // 4 个独立整理维度：按城市 / 按人物 / 相似照片 / 相似视频
            HStack(spacing: 3) {
                ForEach(ScanMode.allCases) { mode in
                    modePill(mode)
                }
            }
            .padding(3)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 13, style: .continuous))

            if vm.scanning {
                VStack(spacing: 6) {
                    ProgressView(value: vm.scanProgress)
                        .progressViewStyle(.linear)
                        .tint(.blue)
                    HStack {
                        Text(vm.scanStage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(vm.scanProgress * 100))%")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.blue)
                    }
                }
                .padding(.vertical, 2)
                .transition(.opacity)
            } else {
                Button {
                    Task {
                        await vm.scan()
                        onOpenGroups?()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: vm.selectedMode.icon)
                            .font(.subheadline.weight(.semibold))
                        Text(vm.selectedMode.actionTitle)
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10.5)
                    .background(Color.blue, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
        }
        .padding(14)
        .studioCard(cornerRadius: 20)
    }

    private func modePill(_ mode: ScanMode) -> some View {
        let selected = vm.selectedMode == mode
        return Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                vm.selectedMode = mode
            }
        } label: {
            Text(mode.rawValue)
                .font(.caption.weight(selected ? .semibold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(
                    selected ? Color(.systemBackground) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .shadow(color: selected ? .black.opacity(0.06) : .clear, radius: 2, y: 1)
                .foregroundStyle(selected ? .primary : .secondary)
        }
        .buttonStyle(.plain)
        .disabled(vm.scanning)
    }

    // MARK: - 照片网格

    private var photoGrid: some View {
        ScrollView {
            LazyVStack(spacing: 12, pinnedViews: []) {
                if !isSelecting {
                    smartWorkbenchCard
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                }

                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(library.allAssets) { item in
                        gridCell(item)
                    }
                }
                .background(Color(.systemBackground))
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    private func gridCell(_ item: PhotoItem) -> some View {
        let isSelected = isSelecting && selectedIDs.contains(item.id)
        return LibraryGridCell(
            item: item,
            library: library,
            isSelecting: isSelecting,
            isSelected: isSelected,
            onTap: {
                if isSelecting {
                    toggleSelection(item.id)
                } else {
                    selectedDetailID = item.id
                }
            },
            onShare: {
                Task { await shareItems([item]) }
            },
            onQueueDelete: {
                vm.reviewStore.mark(item.id, groupID: "library", action: .delete)
                showToast("已加入待清理队列")
            },
            onDeleteNow: {
                Task {
                    if await vm.deleteAssetsNow([item.id]) {
                        showToast("已移入系统最近删除")
                    }
                }
            },
            onAppearCell: {
                preheatCoordinator.preheatIfNeeded(for: item.id, in: library.allAssets, library: library)
            }
        )
        .equatable()
    }

    // MARK: - 悬浮玻璃多选栏

    private var floatingSelectionBar: some View {
        HStack(spacing: 12) {
            Button(selectedIDs.count == library.allAssets.count ? "全不选" : "全选") {
                if selectedIDs.count == library.allAssets.count {
                    selectedIDs.removeAll()
                } else {
                    selectedIDs = Set(library.allAssets.map(\.id))
                }
            }
            .font(.subheadline.weight(.medium))

            Spacer()

            Text("已选 \(selectedIDs.count)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)

            Button {
                for id in selectedIDs {
                    vm.reviewStore.mark(id, groupID: "library", action: .delete)
                }
                let count = selectedIDs.count
                selectedIDs.removeAll()
                isSelecting = false
                showToast("已将 \(count) 项加入待清理")
            } label: {
                Image(systemName: "checklist")
                    .font(.subheadline.weight(.semibold))
                    .padding(9)
                    .background(Color(.tertiarySystemFill), in: Circle())
            }
            .disabled(selectedIDs.isEmpty)

            Button {
                let chosen = library.allAssets.filter { selectedIDs.contains($0.id) }
                Task { await shareItems(chosen) }
            } label: {
                if preparingShare {
                    ProgressView()
                        .padding(9)
                        .background(Color(.tertiarySystemFill), in: Circle())
                } else {
                    Image(systemName: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .padding(9)
                        .background(Color(.tertiarySystemFill), in: Circle())
                }
            }
            .disabled(selectedIDs.isEmpty || preparingShare)

            Button {
                customAlbumTitle = ""
                showAlbumPrompt = true
            } label: {
                Image(systemName: "folder.badge.plus")
                    .font(.subheadline.weight(.semibold))
                    .padding(9)
                    .background(Color(.tertiarySystemFill), in: Circle())
            }
            .disabled(selectedIDs.isEmpty)

            Button(role: .destructive) {
                let ids = Array(selectedIDs)
                Task {
                    let ok = await vm.deleteAssetsNow(ids)
                    if ok {
                        selectedIDs.removeAll()
                        isSelecting = false
                        showToast("已删除 \(ids.count) 项")
                    }
                }
            } label: {
                Label("删除", systemImage: "trash")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .foregroundStyle(.white)
                    .background(selectedIDs.isEmpty ? Color.red.opacity(0.4) : Color.red, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(selectedIDs.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(0.1), radius: 12, y: 4)
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private func toggleSelection(_ id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func shareItems(_ items: [PhotoItem]) async {
        guard !items.isEmpty else { return }
        preparingShare = true
        defer { preparingShare = false }
        if let payload = await library.prepareSharePayload(for: items) {
            sharePayload = payload
        } else {
            showToast("导出分享文件失败")
        }
    }

    private func showToast(_ text: String) {
        withAnimation { feedbackMessage = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if feedbackMessage == text {
                withAnimation { feedbackMessage = nil }
            }
        }
    }
}
