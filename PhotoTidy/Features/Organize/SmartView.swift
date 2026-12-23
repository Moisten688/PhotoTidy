import SwiftUI

/// 智能分组页（Apple Photos「精选集」视觉语言）：
/// - 地点采用 2 列封面卡片、人物采用 3 列圆形头像墙
/// - 相似照片与相似视频彻底分栏展示，采用多帧拼贴卡片预览组内内容
struct SmartView: View {
    @ObservedObject var vm: AppViewModel
    @State private var showSyncSheet = false
    @State private var syncAlertMessage: String?
    @State private var rowToast: String?
    @State private var renamingGroup: PhotoGroup?
    @State private var renameText = ""
    @State private var isMergingSimilar = false
    @State private var mergeSelectedIDs: Set<String> = []
    @State private var mergeSelectionOrder: [String] = []
    @State private var mergeScrollTargetID: String?
    @State private var activeCompareGroup: PhotoGroup?
    @State private var activeGridGroup: PhotoGroup?
    @State private var justLongPressedGroupID: String?

    private let locationColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    private let peopleColumns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                filterBar
                    .padding(.vertical, 8)
                    .background(Color(.systemGroupedBackground))

                if !vm.scanning && !vm.isAutoGrouping && vm.activeResultFilter == .all && (!vm.hasScanned || vm.allGroups.isEmpty) {
                    emptyState
                } else {
                    scrollContent
                }
            }
            .navigationTitle("智能分组")
            .navigationBarTitleDisplayMode(.large)
            .background(Color(.systemGroupedBackground))
            .toolbar {
                if hasSyncableGroups {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showSyncSheet = true
                        } label: {
                            Label("同步相簿", systemImage: "rectangle.stack.badge.plus")
                                .labelStyle(.titleAndIcon)
                                .font(.subheadline.weight(.medium))
                        }
                        .disabled(vm.syncingAlbums)
                    }
                }
            }
            .overlay(alignment: .top) {
                if let toast = rowToast {
                    FloatingToastPill(text: toast)
                        .transition(.move(edge: .top).combined(with: .opacity))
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
                }
            }
            .navigationDestination(item: $activeCompareGroup) { g in
                CompareView(group: g, vm: vm)
            }
            .navigationDestination(item: $activeGridGroup) { g in
                GroupGrid(group: g, vm: vm)
            }
            .onChange(of: vm.activeResultFilter) { _, newFilter in
                if newFilter != .all && newFilter != .similarPhoto && isMergingSimilar {
                    isMergingSimilar = false
                    mergeSelectedIDs.removeAll()
                    mergeSelectionOrder.removeAll()
                }
            }
            .onChange(of: vm.similarityService.similarGroups.count) { _, newCount in
                if newCount < 2 && isMergingSimilar {
                    isMergingSimilar = false
                    mergeSelectedIDs.removeAll()
                    mergeSelectionOrder.removeAll()
                }
            }
            .confirmationDialog("同步到 iOS 原生「照片」相簿", isPresented: $showSyncSheet, titleVisibility: .visible) {
                if !vm.syncableLocationGroups.isEmpty {
                    Button("同步全部地点相簿（\(vm.syncableLocationGroups.count) 个）") {
                        Task { await runSync(vm.syncableLocationGroups) }
                    }
                }
                if !vm.syncablePeopleGroups.isEmpty {
                    Button("同步全部人物相簿（\(vm.syncablePeopleGroups.count) 个）") {
                        Task { await runSync(vm.syncablePeopleGroups) }
                    }
                }
                if !vm.syncableSimilarPhotoGroups.isEmpty {
                    Button("同步全部相似照片与连拍（\(vm.syncableSimilarPhotoGroups.count) 个）") {
                        Task { await runSync(vm.syncableSimilarPhotoGroups) }
                    }
                }
                if !vm.syncableSimilarVideoGroups.isEmpty {
                    Button("同步全部相似视频（\(vm.syncableSimilarVideoGroups.count) 个）") {
                        Task { await runSync(vm.syncableSimilarVideoGroups) }
                    }
                }
                if !allSyncableGroups.isEmpty {
                    Button("同步全部所有分组（\(allSyncableGroups.count) 个）") {
                        Task { await runSync(allSyncableGroups) }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("iOS 相簿采用引用机制，同一张照片可同时出现在地点、人物、相似多个相簿中，不会重复占用存储空间。")
            }
            .alert("系统相簿同步完成", isPresented: Binding(
                get: { syncAlertMessage != nil },
                set: { if !$0 { syncAlertMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(syncAlertMessage ?? "")
            }
            .alert("重命名人物", isPresented: Binding(
                get: { renamingGroup != nil },
                set: { if !$0 { renamingGroup = nil } }
            )) {
                TextField("输入姓名或备注（如：妈妈）", text: $renameText)
                Button("保存") {
                    if let g = renamingGroup {
                        vm.renamePersonGroup(id: g.id, to: renameText)
                        let finalName = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                        showToast("已更名为「\(finalName.isEmpty ? g.title : finalName)」")
                    }
                    renamingGroup = nil
                }
                Button("取消", role: .cancel) { renamingGroup = nil }
            } message: {
                Text("自定义姓名后，对应系统相簿也将使用该名称。")
            }
            .onChange(of: vm.locationGranularity) { _, newValue in
                if vm.hasScanned && !vm.locationService.groups.isEmpty {
                    Task {
                        await vm.locationService.regroupIfAvailable(
                            granularity: newValue,
                            fallbackItems: vm.library.allAssets
                        )
                        vm.saveSnapshot()
                    }
                }
            }
        }
    }

    // MARK: - 顶部独立分类筛选胶囊栏

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ResultFilter.allCases) { f in
                    let selected = vm.activeResultFilter == f
                    let count = badgeCount(for: f)
                    Button {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            vm.activeResultFilter = f
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(f.rawValue)
                                .font(.subheadline.weight(selected ? .semibold : .medium))
                            if count > 0 {
                                Text("\(count)")
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        selected ? Color.white.opacity(0.24) : Color(.tertiarySystemFill),
                                        in: Capsule()
                                    )
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            selected ? Color.blue : Color(.secondarySystemGroupedBackground),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .stroke(selected ? Color.clear : Color.primary.opacity(0.06), lineWidth: 0.6)
                        )
                        .foregroundStyle(selected ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func badgeCount(for filter: ResultFilter) -> Int {
        switch filter {
        case .all:
            return vm.allGroups.count
        case .location:
            return vm.locationService.groups.count
        case .people:
            return vm.faceService.groups.count
        case .similarPhoto:
            return vm.similarityService.burstGroups.count + vm.similarityService.similarGroups.count
        case .similarVideo:
            return vm.similarityService.similarVideoGroups.count
        }
    }

    private var allSyncableGroups: [PhotoGroup] {
        vm.syncableLocationGroups + vm.syncablePeopleGroups + vm.syncableSimilarAndBurstGroups
    }

    private var hasSyncableGroups: Bool {
        !allSyncableGroups.isEmpty
    }

    // MARK: - 空状态（2×2 卡片工作台）

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 24)
                VStack(spacing: 10) {
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.blue.gradient)
                    Text("还没有分组结果")
                        .font(.title3.weight(.bold))
                    Text("选择下方任一整理维度，所有分析均在设备本地安全完成")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 24)

                LazyVGrid(columns: locationColumns, spacing: 12) {
                    ForEach(ScanMode.allCases) { mode in
                        Button {
                            Task { await vm.scan(mode: mode) }
                        } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                Image(systemName: mode.icon)
                                    .font(.title2.weight(.semibold))
                                    .foregroundStyle(accentColor(for: mode))
                                    .frame(width: 42, height: 42)
                                    .background(accentColor(for: mode).opacity(0.12), in: Circle())

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(mode.rawValue)
                                        .font(.headline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(modeSubtitle(for: mode))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .studioCard(cornerRadius: 18)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func accentColor(for mode: ScanMode) -> Color {
        switch mode {
        case .location:     return .teal
        case .people:       return .purple
        case .similar:      return .blue
        case .similarVideo: return .cyan
        }
    }

    private func modeSubtitle(for mode: ScanMode) -> String {
        switch mode {
        case .location:     return "按拍摄城市与国家生成地点专辑"
        case .people:       return "本地人脸聚类生成专属人物集"
        case .similar:      return "找出重复相似写真与连拍瞬间"
        case .similarVideo: return "单独比对重复及重拍视频释放空间"
        }
    }

    // MARK: - 主体滚动内容

    private var scrollContent: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if vm.scanning {
                        statusProgressCard(progress: vm.scanProgress, text: vm.scanStage, tint: .blue)
                    }

                    if vm.syncingAlbums {
                        statusProgressCard(progress: vm.syncProgress, text: vm.syncStage, tint: .indigo)
                    }

                    if vm.isAutoGrouping {
                        inlineStatusPill(icon: nil, text: "检测到新增照片/视频，正在自动归入现有分组…", tint: .blue)
                    } else if let autoMsg = vm.autoGroupingMessage {
                        inlineStatusPill(icon: "checkmark.circle.fill", text: autoMsg, tint: .blue)
                    }

                    if showLocationSection { locationSection }
                    if showPeopleSection { peopleSection }
                    if showSimilarPhotoSection { similarPhotoSection }
                    if showSimilarVideoSection { similarVideoSection }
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

    private var showLocationSection: Bool {
        vm.activeResultFilter == .all || vm.activeResultFilter == .location
    }

    private var showPeopleSection: Bool {
        vm.activeResultFilter == .all || vm.activeResultFilter == .people
    }

    private var showSimilarPhotoSection: Bool {
        vm.activeResultFilter == .all || vm.activeResultFilter == .similarPhoto
    }

    private var showSimilarVideoSection: Bool {
        vm.activeResultFilter == .all || vm.activeResultFilter == .similarVideo
    }

    private func statusProgressCard(progress: Double, text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .tint(tint)
            HStack {
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(Int(progress * 100))%")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(tint)
            }
        }
        .padding(14)
        .studioCard(cornerRadius: 16)
    }

    private func inlineStatusPill(icon: String?, text: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            if let icon {
                Image(systemName: icon)
                    .foregroundStyle(tint)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(tint)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 1. 按地点（2 列封面专辑卡片）

    @ViewBuilder
    private var locationSection: some View {
        if !vm.locationService.groups.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                EditorialSectionHeader(
                    "地点足迹",
                    subtitle: "\(vm.locationService.groups.count) 个地点",
                    icon: "mappin.and.ellipse",
                    accent: .teal
                )

                LazyVGrid(columns: locationColumns, spacing: 12) {
                    ForEach(vm.locationService.groups) { g in
                        locationAlbumCard(g)
                    }
                }
            }
        } else if vm.activeResultFilter == .location {
            promptScanCard(mode: .location, emptyMessage: "尚未进行按城市地点整理")
        }
    }

    private func locationAlbumCard(_ g: PhotoGroup) -> some View {
        ZStack(alignment: .topTrailing) {
            Button {
                activeGridGroup = g
            } label: {
                ZStack(alignment: .bottomLeading) {
                    if let cover = g.cover {
                        CoverThumbView(item: cover, library: vm.library, targetPixelSize: 400)
                    } else {
                        Color(.tertiarySystemFill)
                    }

                    LinearGradient(
                        colors: [.clear, .black.opacity(0.15), .black.opacity(0.72)],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(g.title)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(g.subtitle)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.84))
                            .lineLimit(1)
                    }
                    .padding(12)
                }
                .aspectRatio(1.25, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.6)
                )
            }
            .buttonStyle(.plain)

            HStack(spacing: 5) {
                if vm.syncedGroupIDs.contains(g.id) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.white, .green)
                        .padding(5)
                        .background(.black.opacity(0.35), in: Circle())
                }
                Menu {
                    if g.id != "loc-unknown" && g.id != "loc-no-gps" {
                        Button {
                            Task {
                                if let added = await vm.saveGroupToSystemAlbum(g) {
                                    showToast("已同步「\(g.title)」到系统相簿（新增 \(added) 项）")
                                }
                            }
                        } label: {
                            Label("同步到系统相簿", systemImage: "folder.badge.plus")
                        }
                    }
                    Button {
                        vm.dissolveGroup(g.id)
                        showToast("已取消「\(g.title)」分组（照片仍在图库中）")
                    } label: {
                        Label("取消本分组（保留照片）", systemImage: "folder.badge.minus")
                    }
                    Button(role: .destructive) {
                        let ids = g.items.map(\.id)
                        Task {
                            if await vm.deleteAssetsNow(ids) {
                                showToast("已删除「\(g.title)」(\(ids.count) 项)")
                            }
                        }
                    } label: {
                        Label("删除本组全部", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(.black.opacity(0.42), in: Circle())
                }
            }
            .padding(9)
        }
        .contextMenu {
            if g.id != "loc-unknown" && g.id != "loc-no-gps" {
                Button {
                    Task {
                        if let added = await vm.saveGroupToSystemAlbum(g) {
                            showToast("已同步「\(g.title)」到系统相簿（新增 \(added) 项）")
                        }
                    }
                } label: {
                    Label("同步到系统相簿", systemImage: "folder.badge.plus")
                }
            }
            Button {
                vm.dissolveGroup(g.id)
                showToast("已取消「\(g.title)」分组")
            } label: {
                Label("取消本分组（保留照片）", systemImage: "folder.badge.minus")
            }
            Button(role: .destructive) {
                let ids = g.items.map(\.id)
                Task {
                    if await vm.deleteAssetsNow(ids) {
                        showToast("已删除「\(g.title)」(\(ids.count) 项)")
                    }
                }
            } label: {
                Label("删除本组全部", systemImage: "trash")
            }
        }
    }

    // MARK: - 2. 按人物（Apple Photos 圆形头像墙）

    @ViewBuilder
    private var peopleSection: some View {
        if !vm.faceService.groups.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                EditorialSectionHeader(
                    "人物相簿",
                    subtitle: "\(vm.faceService.groups.count) 个分组",
                    icon: "person.2.fill",
                    accent: .purple
                )

                LazyVGrid(columns: peopleColumns, spacing: 16) {
                    ForEach(vm.faceService.groups) { g in
                        personAvatarCard(g)
                    }
                }
            }
        } else if vm.activeResultFilter == .people {
            promptScanCard(mode: .people, emptyMessage: "尚未进行按人物识别整理")
        }
    }

    private func personAvatarCard(_ g: PhotoGroup) -> some View {
        Button {
            activeGridGroup = g
        } label: {
            VStack(spacing: 8) {
                ZStack(alignment: .bottomTrailing) {
                    if let cover = g.cover {
                        CoverThumbView(item: cover, library: vm.library, targetPixelSize: 300)
                            .aspectRatio(1, contentMode: .fit)
                            .clipShape(Circle())
                    } else {
                        Circle()
                            .fill(Color(.tertiarySystemFill))
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                Image(systemName: "person.fill")
                                    .font(.title2)
                                    .foregroundStyle(.secondary)
                            }
                    }

                    if vm.syncedGroupIDs.contains(g.id) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.white, .green)
                            .background(Circle().fill(Color(.systemGroupedBackground)).padding(-1.5))
                            .padding(3)
                    }
                }
                .overlay(Circle().stroke(Color.primary.opacity(0.08), lineWidth: 0.8))

                VStack(spacing: 2) {
                    Text(g.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(g.items.count) 项")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if g.id.hasPrefix("person-") {
                Button {
                    renameText = g.title
                    renamingGroup = g
                } label: {
                    Label("重命名人物", systemImage: "pencil")
                }
            }
            if g.id != "face-none" {
                Button {
                    Task {
                        if let added = await vm.saveGroupToSystemAlbum(g) {
                            showToast("已同步「\(g.title)」到系统相簿（新增 \(added) 项）")
                        }
                    }
                } label: {
                    Label("同步到系统相簿", systemImage: "folder.badge.plus")
                }
            }
            Button {
                vm.dissolveGroup(g.id)
                showToast("已取消「\(g.title)」分组（照片仍在图库中）")
            } label: {
                Label("取消本分组（保留照片）", systemImage: "folder.badge.minus")
            }
            Button(role: .destructive) {
                let ids = g.items.map(\.id)
                Task {
                    if await vm.deleteAssetsNow(ids) {
                        showToast("已删除「\(g.title)」(\(ids.count) 项)")
                    }
                }
            } label: {
                Label("删除本组全部", systemImage: "trash")
            }
        }
    }

    // MARK: - 3. 相似照片（含连拍聚合，与相似视频彻底分离）

    @ViewBuilder
    private var similarPhotoSection: some View {
        let hasPhotoGroups = !vm.similarityService.burstGroups.isEmpty || !vm.similarityService.similarGroups.isEmpty
        if hasPhotoGroups {
            VStack(alignment: .leading, spacing: 18) {
                if !vm.similarityService.burstGroups.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        EditorialSectionHeader(
                            "连拍聚合",
                            subtitle: "\(vm.similarityService.burstGroups.count) 组",
                            icon: "square.stack.3d.up.fill",
                            accent: .orange
                        )
                        ForEach(vm.similarityService.burstGroups) { g in
                            compareCollageCard(g, isVideoGroup: false, accent: .orange)
                        }
                    }
                }

                if !vm.similarityService.similarGroups.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        EditorialSectionHeader(
                            "相似照片",
                            subtitle: "\(vm.similarityService.similarGroups.count) 组",
                            icon: "photo.on.rectangle.angled",
                            accent: .blue
                        ) {
                            if vm.similarityService.similarGroups.count >= 2 {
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
                        ForEach(vm.similarityService.similarGroups) { g in
                            compareCollageCard(
                                g,
                                isVideoGroup: false,
                                accent: .blue,
                                canMerge: vm.similarityService.similarGroups.count >= 2
                            )
                            .id(g.id)
                        }
                    }
                }
            }
        } else if vm.activeResultFilter == .similarPhoto {
            promptScanCard(
                mode: .similar,
                emptyMessage: vm.hasScanned
                    ? "未发现连拍或相似照片（可在「设置」调高相似度阈值后重新扫描）"
                    : "尚未进行相似照片查找"
            )
        }
    }

    // MARK: - 4. 相似视频（完全独立栏目）

    @ViewBuilder
    private var similarVideoSection: some View {
        if !vm.similarityService.similarVideoGroups.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                EditorialSectionHeader(
                    "相似视频",
                    subtitle: "\(vm.similarityService.similarVideoGroups.count) 组",
                    icon: "video.fill",
                    accent: .cyan
                )
                ForEach(vm.similarityService.similarVideoGroups) { g in
                    compareCollageCard(g, isVideoGroup: true, accent: .cyan)
                }
            }
        } else if vm.activeResultFilter == .similarVideo {
            promptScanCard(
                mode: .similarVideo,
                emptyMessage: vm.hasScanned
                    ? "未发现重复或连续重拍的相似视频"
                    : "尚未进行相似视频查找"
            )
        }
    }

    private func compareCollageCard(
        _ g: PhotoGroup,
        isVideoGroup: Bool,
        accent: Color,
        canMerge: Bool = false
    ) -> some View {
        let deleteUnit = isVideoGroup ? "段视频" : "张"
        let selectingForMerge = canMerge && isMergingSimilar
        let isSelected = mergeSelectedIDs.contains(g.id)

        return collageCardBody(
            g,
            isVideoGroup: isVideoGroup,
            accent: accent,
            selecting: selectingForMerge,
            isSelected: isSelected,
            showMergeHint: canMerge
        )
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onTapGesture {
            if justLongPressedGroupID == g.id {
                justLongPressedGroupID = nil
                return
            }
            if selectingForMerge {
                toggleMergeSelection(g.id)
            } else {
                activeCompareGroup = g
            }
        }
        .onLongPressGesture(minimumDuration: 0.35, maximumDistance: 14) {
            if canMerge {
                startMergeSelection(with: g.id)
            }
        }
        .overlay(alignment: .topTrailing) {
            if !selectingForMerge {
                Menu {
                    if let best = QualityScorer.pickBest(g.items), g.items.count >= 2 {
                        Button {
                            let toDelete = g.items.filter { $0.id != best.id }.map(\.id)
                            Task {
                                if await vm.deleteAssetsNow(toDelete) {
                                    showToast("已保留画质最佳 1 \(isVideoGroup ? "段" : "张")，删除其余 \(toDelete.count) \(deleteUnit)")
                                }
                            }
                        } label: {
                            Label("留最佳，删其余", systemImage: "sparkles")
                        }
                    }
                    if canMerge {
                        Button {
                            startMergeSelection(with: g.id)
                        } label: {
                            Label("选中并合并分组", systemImage: "arrow.triangle.merge")
                        }
                    }
                    Button {
                        Task {
                            if let added = await vm.saveGroupToSystemAlbum(g) {
                                showToast("已同步「\(g.title)」到系统相簿（新增 \(added) 项）")
                            }
                        }
                    } label: {
                        Label("同步到系统相簿", systemImage: "folder.badge.plus")
                    }
                    Button {
                        vm.dissolveGroup(g.id)
                        showToast("已取消「\(g.title)」分组（文件仍在图库中）")
                    } label: {
                        Label("取消本分组（保留文件）", systemImage: "folder.badge.minus")
                    }
                    Divider()
                    Button(role: .destructive) {
                        let ids = g.items.map(\.id)
                        Task {
                            if await vm.deleteAssetsNow(ids) {
                                showToast("已删除「\(g.title)」全部 \(ids.count) \(deleteUnit)")
                            }
                        }
                    } label: {
                        Label("删除本组全部", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(.black.opacity(0.45), in: Circle())
                }
                .padding(9)
            }
        }
        .studioCard(cornerRadius: 18)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(isSelected ? Color.blue : Color.clear, lineWidth: isSelected ? 2.2 : 0)
        )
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

    private func collageCardBody(
        _ g: PhotoGroup,
        isVideoGroup: Bool,
        accent: Color,
        selecting: Bool,
        isSelected: Bool,
        showMergeHint: Bool = false
    ) -> some View {
        VStack(spacing: 0) {
            CollagePreviewStrip(
                items: g.items,
                library: vm.library,
                showVideoBadges: isVideoGroup,
                maxItems: isVideoGroup ? 2 : 3
            )
            .frame(height: isVideoGroup ? 130 : 112)
            .clipped()

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(g.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(g.subtitle)
                        if vm.syncedGroupIDs.contains(g.id) {
                            Text("· 已同步")
                                .foregroundStyle(.green)
                        } else if showMergeHint && !selecting {
                            Text("· 长按多选合并")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if selecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? .blue : .secondary)
                } else {
                    Label("对比挑选", systemImage: "chevron.right")
                        .labelStyle(.titleAndIcon)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(accent.opacity(0.12), in: Capsule())
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
        }
    }

    private func promptScanCard(mode: ScanMode, emptyMessage: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: mode.icon)
                .font(.title.weight(.semibold))
                .foregroundStyle(accentColor(for: mode))
                .frame(width: 56, height: 56)
                .background(accentColor(for: mode).opacity(0.12), in: Circle())

            Text(emptyMessage)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button {
                Task { await vm.scan(mode: mode) }
            } label: {
                Label(mode.actionTitle, systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(accentColor(for: mode))
            .clipShape(Capsule())
            .disabled(vm.scanning)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .padding(.horizontal, 20)
        .studioCard(cornerRadius: 20)
    }

    private func runSync(_ targets: [PhotoGroup]) async {
        let summary = await vm.syncGroupsToSystemAlbums(targets)
        if summary.failedCount == 0 {
            syncAlertMessage = "已成功在 iOS 原生「照片」App 中整理 \(summary.albumsProcessed) 个相簿（本次新增 \(summary.photosAdded) 张照片/视频）。打开系统「照片 → 相簿」即可查看。"
        } else {
            syncAlertMessage = "已整理 \(summary.albumsProcessed) 个相簿（新增 \(summary.photosAdded) 项），另有 \(summary.failedCount) 个分组写入失败。"
        }
    }

    private func showToast(_ text: String) {
        withAnimation { rowToast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if rowToast == text {
                withAnimation { rowToast = nil }
            }
        }
    }
}

// MARK: - 分组照片网格

struct GroupGrid: View {
    let group: PhotoGroup
    @ObservedObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var toast: String?
    @State private var sharePayload: SharePayload?
    @State private var preparingShare = false
    @State private var detailItemID: String?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

    private var liveItems: [PhotoItem] {
        vm.group(withID: group.id)?.items ?? []
    }

    var body: some View {
        ScrollView {
            if liveItems.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 44))
                        .foregroundStyle(.secondary)
                    Text("该分组已空或已取消")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Button("返回分组列表") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .clipShape(Capsule())
                }
                .padding(.top, 80)
            } else {
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(liveItems) { item in
                        cell(item)
                    }
                }
            }
        }
        .background(Color(.systemBackground))
        .navigationTitle(group.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !isSelecting && !liveItems.isEmpty {
                    Menu {
                        if group.id != "loc-unknown" && group.id != "loc-no-gps" && group.id != "face-none" {
                            Button {
                                Task {
                                    var currentGroup = group
                                    currentGroup.items = liveItems
                                    if let added = await vm.saveGroupToSystemAlbum(currentGroup) {
                                        showToast("已添加到系统相簿（新增 \(added) 项）")
                                    }
                                }
                            } label: {
                                Label("同步到系统相簿", systemImage: "folder.badge.plus")
                            }
                        }
                        Button {
                            vm.dissolveGroup(group.id)
                            dismiss()
                        } label: {
                            Label("取消本分组（保留照片）", systemImage: "folder.badge.minus")
                        }
                        Button(role: .destructive) {
                            let ids = liveItems.map(\.id)
                            Task {
                                if await vm.deleteAssetsNow(ids) {
                                    showToast("已删除本组全部 \(ids.count) 项")
                                }
                            }
                        } label: {
                            Label("删除本组全部", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                if !liveItems.isEmpty {
                    Button(isSelecting ? "完成" : "选择") {
                        withAnimation {
                            isSelecting.toggle()
                            if !isSelecting { selectedIDs.removeAll() }
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                selectionBar
            }
        }
        .overlay(alignment: .top) {
            if let toast {
                FloatingToastPill(text: toast)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .sheet(item: $sharePayload) { payload in
            ShareSheet(payload: payload)
        }
        .navigationDestination(item: $detailItemID) { detailID in
            PhotoDetailView(items: liveItems, initialID: detailID, library: vm.library) { deletedID in
                await vm.deleteAssetsNow([deletedID])
            }
        }
    }

    @ViewBuilder
    private func cell(_ item: PhotoItem) -> some View {
        if isSelecting {
            let isSelected = selectedIDs.contains(item.id)
            Button {
                if isSelected { selectedIDs.remove(item.id) } else { selectedIDs.insert(item.id) }
            } label: {
                PhotoThumb(item: item, library: vm.library)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isSelected ? .white : .white.opacity(0.9),
                                             isSelected ? .blue : .black.opacity(0.35))
                            .padding(6)
                    }
                    .overlay {
                        if isSelected {
                            Color.blue.opacity(0.2)
                        }
                    }
            }
            .buttonStyle(.plain)
        } else {
            Button {
                detailItemID = item.id
            } label: {
                PhotoThumb(item: item, library: vm.library)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button {
                    Task { await shareItems([item]) }
                } label: {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
                Button {
                    vm.removeItemFromGroup(itemID: item.id, groupID: group.id)
                    showToast("已将该项移出当前分组")
                } label: {
                    Label("移出本分组（保留文件）", systemImage: "minus.circle")
                }
                Button {
                    vm.reviewStore.mark(item.id, groupID: group.id, action: .delete)
                    showToast("已加入待清理队列")
                } label: {
                    Label("加入待清理", systemImage: "checklist")
                }
                Button(role: .destructive) {
                    Task {
                        if await vm.deleteAssetsNow([item.id]) {
                            showToast("已移入系统最近删除")
                        }
                    }
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 8) {
            Button(selectedIDs.count == liveItems.count ? "全不选" : "全选") {
                if selectedIDs.count == liveItems.count {
                    selectedIDs.removeAll()
                } else {
                    selectedIDs = Set(liveItems.map(\.id))
                }
            }
            .font(.subheadline.weight(.medium))

            Spacer()

            Text("已选 \(selectedIDs.count)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)

            Button {
                let chosen = liveItems.filter { selectedIDs.contains($0.id) }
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
                let ids = selectedIDs
                vm.removeItemsFromGroup(itemIDs: ids, groupID: group.id)
                selectedIDs.removeAll()
                isSelecting = false
                showToast("已将 \(ids.count) 项移出本分组")
            } label: {
                Image(systemName: "minus.circle")
                    .font(.subheadline.weight(.semibold))
                    .padding(9)
                    .background(Color(.tertiarySystemFill), in: Circle())
            }
            .disabled(selectedIDs.isEmpty)

            Button {
                for id in selectedIDs {
                    vm.reviewStore.mark(id, groupID: group.id, action: .delete)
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

            Button(role: .destructive) {
                let ids = Array(selectedIDs)
                Task {
                    if await vm.deleteAssetsNow(ids) {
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

    private func shareItems(_ items: [PhotoItem]) async {
        guard !items.isEmpty else { return }
        preparingShare = true
        defer { preparingShare = false }
        if let payload = await vm.library.prepareSharePayload(for: items) {
            sharePayload = payload
        } else {
            showToast("导出分享文件失败")
        }
    }

    private func showToast(_ text: String) {
        withAnimation { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if toast == text {
                withAnimation { toast = nil }
            }
        }
    }
}
