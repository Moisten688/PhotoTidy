import SwiftUI
import Photos
import AVKit
import AVFoundation

/// 对比挑选页（Apple Studio 风格）：
/// - 滑动模式：
///   - 一键对比播放 / 暂停（自动轮播组内照片，肉眼对比构图/闭眼/清晰度差异）
///   - 相似照片点「保留」（或右滑）：保留当前照片并直接将同组其余照片移入系统「最近删除」
///   - 左滑/点「删除」：立即删除当前照片；上滑/下滑：无损浏览上下张
///   - 双指捏合 / 双击放大查看细节
/// - 并排模式：
///   - 完整比例自适应卡片（aspectFit），绝不裁切角落，100% 看到整张照片
///   - 点选设为「保留目标」、全屏查看、单张删除或「保留选中，其余删除」
struct CompareView: View {
    let group: PhotoGroup
    @ObservedObject var vm: AppViewModel
    let library: PhotoLibraryService
    @EnvironmentObject var reviewStore: ReviewStore
    @Environment(\.dismiss) private var dismiss

    @State private var mode: Mode = .stack
    @State private var index = 0
    @State private var bestID: String?
    @State private var dragOffset = CGSize.zero
    @State private var cardScale: CGFloat = 1.0
    @State private var lastCardScale: CGFloat = 1.0
    @State private var cardPanOffset: CGSize = .zero
    @State private var lastCardPanOffset: CGSize = .zero
    @State private var stackCardSize: CGSize = .zero
    @State private var lastActiveItem: PhotoItem?
    @State private var detailInitialID: String?
    @State private var showSummary = false
    @State private var statusToast: String?
    @State private var deleting = false
    @State private var dissolvedNotice = false
    @State private var showMergePicker = false
    @State private var sharePayload: SharePayload?
    @State private var preparingShare = false

    // 一键对比轮播与视频内联播放状态
    @State private var isPlaying = false
    @State private var playbackTask: Task<Void, Never>?
    @State private var playingVideoID: String?

    enum Mode: String, CaseIterable {
        case stack = "滑动"
        case grid = "并排"
    }

    init(group: PhotoGroup, vm: AppViewModel) {
        self.group = group
        self.vm = vm
        self.library = vm.library
    }

    private var items: [PhotoItem] {
        vm.group(withID: group.id)?.items ?? []
    }

    private var isVideoGroup: Bool {
        group.id.hasPrefix("sim-video-") || items.first?.mediaType == .video
    }

    private var unitLabel: String {
        isVideoGroup ? "段" : "张"
    }

    private let gridColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()

            VStack(spacing: 12) {
                headerBar
                    .zIndex(10)
                if items.isEmpty {
                    emptyGroupView
                } else {
                    if mode == .stack {
                        stackBody
                            .zIndex(1)
                    } else {
                        gridBody
                            .zIndex(1)
                    }
                    bottomDock
                        .zIndex(10)
                }
            }
            .padding(.bottom, 10)
        }
        .navigationTitle(group.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !items.isEmpty {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        if mode == .stack, let current = items[safe: index] {
                            Button {
                                removeCurrentFromGroup(current)
                            } label: {
                                Label("将当前\(unitLabel)移出分组（不删除）", systemImage: "minus.circle")
                            }
                        }
                        if vm.similarityService.similarGroups.contains(where: { $0.id == group.id })
                            && vm.similarityService.similarGroups.count >= 2 {
                            Button {
                                stopPlayback()
                                showMergePicker = true
                            } label: {
                                Label("合并其他相似照片组…", systemImage: "arrow.triangle.merge")
                            }
                        }
                        Button {
                            dissolveCurrentGroup()
                        } label: {
                            Label("取消本分组（全部保留）", systemImage: "folder.badge.minus")
                        }
                        Divider()
                        Button(role: .destructive) {
                            Task { await deleteAllInGroup() }
                        } label: {
                            Label("全部删除", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .disabled(deleting)

                    Button(role: .destructive) {
                        Task { await deleteAllInGroup() }
                    } label: {
                        Label("全部删除", systemImage: "trash")
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                    .disabled(deleting)
                }
            }
        }
        .onAppear {
            if bestID == nil { bestID = QualityScorer.pickBest(items)?.id }
            if lastActiveItem == nil { lastActiveItem = items[safe: index] }
        }
        .onDisappear {
            stopPlayback()
            playingVideoID = nil
        }
        .onChange(of: mode) { _, newMode in
            playingVideoID = nil
            if newMode != .stack {
                stopPlayback()
            }
        }
        .onChange(of: index) { _, newIndex in
            playingVideoID = nil
            transferZoomFocusIfNeeded(to: items[safe: newIndex])
        }
        .onChange(of: items.count) { _, newCount in
            if newCount <= 1 {
                stopPlayback()
            }
            if newCount == 0 {
                index = 0
                resetCardZoom()
                lastActiveItem = nil
            } else {
                if index >= newCount {
                    index = max(0, newCount - 1)
                }
                transferZoomFocusIfNeeded(to: items[safe: index])
            }
            if let currentBest = bestID, !items.contains(where: { $0.id == currentBest }) {
                bestID = QualityScorer.pickBest(items)?.id
            }
        }
        .task(id: "\(index)-\(items.count)-\(mode.rawValue)") {
            guard mode == .stack, !items.isEmpty else { return }
            let prefetchIndices = [index, index + 1, index - 1, index + 2]
                .filter { items.indices.contains($0) }
            let targets = prefetchIndices.map { items[$0] }
            CompareImageCache.shared.prefetch(items: targets, library: library, targetDimension: 2400)
        }
        .sheet(isPresented: $showSummary) { summaryView }
        .sheet(isPresented: $showMergePicker) {
            let currentGroup = vm.group(withID: group.id) ?? group
            MergeSimilarGroupSheet(
                sourceGroup: currentGroup,
                candidates: vm.similarityService.similarGroups.filter { $0.id != group.id },
                library: library
            ) { target in
                if let merged = vm.mergeSimilarPhotoGroups(orderedIDs: [group.id, target.id]) {
                    showToast("已合并「\(target.title)」，当前共 \(merged.items.count) \(unitLabel)")
                }
            }
        }
        .sheet(item: $sharePayload) { payload in
            ShareSheet(payload: payload)
        }
        .navigationDestination(isPresented: Binding(
            get: { detailInitialID != nil },
            set: { if !$0 { detailInitialID = nil } }
        )) {
            if let initialID = detailInitialID {
                PhotoDetailView(
                    items: items,
                    initialID: initialID,
                    library: library,
                    preserveZoomWhenSwitching: true
                ) { deletedID in
                    await vm.deleteAssetsNow([deletedID])
                }
            }
        }
        .overlay(alignment: .top) { toastView }
    }

    private var emptyGroupView: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill((dissolvedNotice ? Color.blue : Color.green).opacity(0.14))
                    .frame(width: 84, height: 84)
                Image(systemName: dissolvedNotice ? "folder.badge.minus" : "checkmark.circle.fill")
                    .font(.system(size: 42))
                    .foregroundStyle(dissolvedNotice ? .blue : .green)
            }
            Text(dissolvedNotice ? "本分组已取消" : "本组已清理完成")
                .font(.title3.weight(.semibold))
            Text(dissolvedNotice
                 ? "分组内的照片与视频均完整保留在您的图库中。"
                 : "保留的照片已留在图库，其余已移入系统「最近删除」。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button("返回列表") { dismiss() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .clipShape(Capsule())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 顶部控制栏

    private var headerBar: some View {
        HStack(spacing: 10) {
            if mode == .stack && !items.isEmpty {
                HStack(spacing: 6) {
                    Button {
                        stopPlayback()
                        navigate(by: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.bold))
                            .frame(width: 34, height: 34)
                            .background(Color(.tertiarySystemFill), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(index <= 0)

                    Text("\(min(index + 1, items.count)) / \(items.count)")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .frame(minWidth: 46)

                    Button {
                        stopPlayback()
                        navigate(by: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .frame(width: 34, height: 34)
                            .background(Color(.tertiarySystemFill), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(index >= items.count - 1)
                }
            } else {
                Text("共 \(items.count) \(unitLabel) · 轻点选为保留")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if mode == .stack && items.count > 1 {
                Button {
                    togglePlayback()
                } label: {
                    Label(
                        isPlaying ? "暂停" : (isVideoGroup ? "轮播" : "播放"),
                        systemImage: isPlaying ? "pause.fill" : (isVideoGroup ? "rectangle.stack.badge.play" : "play.fill")
                    )
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(isPlaying ? Color.orange : Color.accentColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(isPlaying ? .white : Color.accentColor)
                }
                .buttonStyle(.plain)
            }

            Picker("模式", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { m in Text(m.rawValue).tag(m) }
            }
            .pickerStyle(.segmented)
            .frame(width: 116)
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    // MARK: - 滑动模式

    private var stackBody: some View {
        GeometryReader { geo in
            let cardSize = CGSize(width: max(1, geo.size.width - 28), height: max(1, geo.size.height))
            ZStack {
                if index + 1 < items.count && !isPlaying && cardScale <= 1.01 {
                    card(items[index + 1])
                        .frame(width: cardSize.width, height: cardSize.height)
                        .scaleEffect(0.94)
                        .offset(y: 14)
                        .opacity(0.55)
                        .allowsHitTesting(false)
                }

                if index < items.count {
                    let current = items[index]
                    let isPlayingInlineVideo = current.mediaType == .video && playingVideoID == current.id
                    card(current)
                        .frame(width: cardSize.width, height: cardSize.height)
                        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .offset(dragOffset)
                        .rotationEffect(.degrees((cardScale > 1.01 || isPlayingInlineVideo) ? 0 : Double(dragOffset.width) / 24))
                        .overlay(swipeHint.allowsHitTesting(false))
                        .gesture(
                            cardDragGesture(in: cardSize, for: current),
                            including: isPlayingInlineVideo ? .subviews : .all
                        )
                        .simultaneousGesture(
                            cardMagnifyGesture(in: cardSize, for: current),
                            including: isPlayingInlineVideo ? .subviews : .all
                        )
                        .simultaneousGesture(
                            SpatialTapGesture(count: 2)
                                .onEnded { value in
                                    guard current.mediaType != .video else { return }
                                    stopPlayback()
                                    withAnimation(.spring(response: 0.28)) {
                                        if cardScale > 1.01 {
                                            resetCardZoom()
                                        } else {
                                            let targetScale: CGFloat = 2.5
                                            let tapPan = CompareZoomMath.panOffsetForDoubleTap(
                                                at: value.location,
                                                in: cardSize,
                                                imageSize: imagePixelSize(for: current),
                                                targetScale: targetScale
                                            )
                                            cardScale = targetScale
                                            lastCardScale = targetScale
                                            cardPanOffset = tapPan
                                            lastCardPanOffset = tapPan
                                        }
                                    }
                                },
                            including: isPlayingInlineVideo ? .subviews : .all
                        )
                        .overlay(alignment: .bottomTrailing) {
                            if cardScale > 1.01 {
                                Button {
                                    withAnimation(.spring(response: 0.25)) {
                                        resetCardZoom()
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                                        Text(String(format: "%.1f× · 还原", cardScale))
                                    }
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(.black.opacity(0.68), in: Capsule())
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .padding(12)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            HStack(spacing: 8) {
                                if isPlaying {
                                    HStack(spacing: 4) {
                                        Circle()
                                            .fill(.orange)
                                            .frame(width: 6, height: 6)
                                        Text("对比播放中")
                                            .font(.caption2.weight(.semibold))
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.black.opacity(0.65), in: Capsule())
                                }
                                if isPlayingInlineVideo {
                                    Button {
                                        playingVideoID = nil
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "xmark")
                                            Text("退出播放")
                                        }
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(.black.opacity(0.65), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                                Button {
                                    removeCurrentFromGroup(current)
                                } label: {
                                    Image(systemName: "minus.circle")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                        .padding(9)
                                        .background(.black.opacity(0.55), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("移出本分组")
                                Button {
                                    stopPlayback()
                                    playingVideoID = nil
                                    Task { await sharePhoto(current) }
                                } label: {
                                    Image(systemName: "square.and.arrow.up")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                        .padding(9)
                                        .background(.black.opacity(0.55), in: Circle())
                                }
                                .buttonStyle(.plain)
                                Button {
                                    stopPlayback()
                                    playingVideoID = nil
                                    detailInitialID = current.id
                                } label: {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                        .padding(9)
                                        .background(.black.opacity(0.55), in: Circle())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(12)
                        }
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 48)).foregroundStyle(.green)
                        Text("已浏览完所有照片").font(.headline)
                        HStack(spacing: 12) {
                            Button("从头查看") { index = 0 }
                                .buttonStyle(.bordered)
                                .clipShape(Capsule())
                            Button("查看汇总") { showSummary = true }
                                .buttonStyle(.borderedProminent)
                                .clipShape(Capsule())
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { stackCardSize = cardSize }
            .onChange(of: cardSize) { _, newSize in stackCardSize = newSize }
        }
        .clipped()
        .contentShape(Rectangle())
    }

    private var swipeHint: some View {
        ZStack {
            if abs(dragOffset.width) >= abs(dragOffset.height) {
                if dragOffset.width < -24 {
                    hintLabel("删除", systemImage: "trash", color: .red, align: .trailing)
                } else if dragOffset.width > 24 {
                    let keepText = group.kind == .similar ? "保留此\(unitLabel)" : "保留"
                    hintLabel(keepText, systemImage: "checkmark.circle.fill", color: .green, align: .leading)
                }
            } else {
                if dragOffset.height < -30 {
                    labelBody("下一\(unitLabel)", systemImage: "arrow.up", color: .blue)
                } else if dragOffset.height > 30 {
                    labelBody("上一\(unitLabel)", systemImage: "arrow.down", color: .blue)
                }
            }
        }
    }

    private func hintLabel(_ text: String, systemImage: String, color: Color, align: HorizontalAlignment) -> some View {
        HStack {
            if align == .leading { labelBody(text, systemImage: systemImage, color: color); Spacer() }
            else { Spacer(); labelBody(text, systemImage: systemImage, color: color) }
        }
        .padding(20)
    }

    private func labelBody(_ text: String, systemImage: String, color: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.headline.bold())
            .foregroundStyle(color)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
    }

    private func cardMagnifyGesture(in cardSize: CGSize, for item: PhotoItem) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                stopPlayback()
                dragOffset = .zero
                let nextScale = max(1.0, min(5.0, lastCardScale * value.magnification))
                cardScale = nextScale
                let clamped = clampedPanOffset(cardPanOffset, in: cardSize, scale: nextScale, for: item)
                cardPanOffset = clamped
            }
            .onEnded { _ in
                if cardScale <= 1.05 {
                    withAnimation(.spring()) { resetCardZoom() }
                } else {
                    lastCardScale = cardScale
                    let clamped = clampedPanOffset(cardPanOffset, in: cardSize, scale: cardScale, for: item)
                    cardPanOffset = clamped
                    lastCardPanOffset = clamped
                }
            }
    }

    private func cardDragGesture(in cardSize: CGSize, for item: PhotoItem) -> some Gesture {
        DragGesture()
            .onChanged { v in
                stopPlayback()
                if cardScale > 1.01 {
                    let raw = CGSize(
                        width: lastCardPanOffset.width + v.translation.width,
                        height: lastCardPanOffset.height + v.translation.height
                    )
                    cardPanOffset = clampedPanOffset(raw, in: cardSize, scale: cardScale, for: item)
                } else {
                    dragOffset = v.translation
                }
            }
            .onEnded { v in
                if cardScale > 1.01 {
                    lastCardPanOffset = cardPanOffset
                    return
                }
                let w = v.translation.width
                let h = v.translation.height
                if abs(w) >= abs(h) {
                    if w < -100 {
                        Task { await deleteCurrent() }
                    } else if w > 100 {
                        Task { await handleKeepAction() }
                    } else {
                        withAnimation(.spring()) { dragOffset = .zero }
                    }
                } else {
                    if h < -70 {
                        withAnimation(.spring()) {
                            dragOffset = .zero
                            navigate(by: 1)
                        }
                    } else if h > 70 {
                        withAnimation(.spring()) {
                            dragOffset = .zero
                            navigate(by: -1)
                        }
                    } else {
                        withAnimation(.spring()) { dragOffset = .zero }
                    }
                }
            }
    }

    private func imagePixelSize(for item: PhotoItem) -> CGSize {
        CGSize(width: item.pixelWidth, height: item.pixelHeight)
    }

    private func clampedPanOffset(_ offset: CGSize, in cardSize: CGSize, scale: CGFloat, for item: PhotoItem) -> CGSize {
        CompareZoomMath.clampedPanOffset(
            offset,
            imageSize: imagePixelSize(for: item),
            in: cardSize,
            scale: scale
        )
    }

    private func transferZoomFocusIfNeeded(to newItem: PhotoItem?) {
        defer { lastActiveItem = newItem }
        guard cardScale > 1.01,
              let newItem,
              let previousItem = lastActiveItem,
              previousItem.id != newItem.id,
              stackCardSize.width > 0,
              stackCardSize.height > 0 else {
            return
        }
        let mapped = CompareZoomMath.transferredPanOffset(
            from: imagePixelSize(for: previousItem),
            to: imagePixelSize(for: newItem),
            in: stackCardSize,
            scale: cardScale,
            panOffset: cardPanOffset
        )
        cardPanOffset = mapped
        lastCardPanOffset = mapped
    }

    private func removeCurrentFromGroup(_ item: PhotoItem) {
        stopPlayback()
        playingVideoID = nil
        vm.removeItemFromGroup(itemID: item.id, groupID: group.id)
        if vm.group(withID: group.id) == nil {
            dissolvedNotice = true
            showToast("已移出，本分组已自动解散")
        } else {
            showToast("已将该\(unitLabel)移出当前分组")
        }
    }

    private func dissolveCurrentGroup() {
        stopPlayback()
        playingVideoID = nil
        dissolvedNotice = true
        vm.dissolveGroup(group.id)
        dismiss()
    }

    private func navigate(by delta: Int) {
        let next = index + delta
        guard next >= 0 && next < items.count else { return }
        dragOffset = .zero
        index = next
    }

    private func resetCardZoom() {
        cardScale = 1.0
        lastCardScale = 1.0
        cardPanOffset = .zero
        lastCardPanOffset = .zero
    }

    // MARK: - 一键对比播放 / 暂停

    private func togglePlayback() {
        if isPlaying {
            stopPlayback()
        } else {
            startPlayback()
        }
    }

    private func startPlayback() {
        guard items.count > 1 else { return }
        playingVideoID = nil
        if index >= items.count { index = 0 }
        isPlaying = true
        playbackTask?.cancel()
        playbackTask = Task { @MainActor in
            while !Task.isCancelled && isPlaying {
                try? await Task.sleep(nanoseconds: 950_000_000)
                guard !Task.isCancelled && isPlaying, items.count > 1 else { break }
                if cardScale > 1.01 {
                    index = (index + 1) % items.count
                } else {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        index = (index + 1) % items.count
                    }
                }
            }
        }
    }

    private func stopPlayback() {
        isPlaying = false
        playbackTask?.cancel()
        playbackTask = nil
    }

    // MARK: - 删除与保留动作

    private func deleteCurrent() async {
        stopPlayback()
        playingVideoID = nil
        guard index < items.count, !deleting else {
            withAnimation(.spring()) { dragOffset = .zero }
            return
        }
        deleting = true
        defer { deleting = false }

        let target = items[index]
        let ok = await vm.deleteAssetsNow([target.id])
        withAnimation(.spring()) { dragOffset = .zero }
        if ok {
            showToast("已删除，移入系统最近删除")
            if index >= items.count && !items.isEmpty {
                index = items.count - 1
            }
        }
    }

    /// 删除当前分组里的全部照片（移入系统「最近删除」，仅弹一次系统确认框）。
    private func deleteAllInGroup() async {
        stopPlayback()
        playingVideoID = nil
        let allIDs = items.map(\.id)
        guard !allIDs.isEmpty, !deleting else { return }
        deleting = true
        defer { deleting = false }

        if await vm.deleteAssetsNow(allIDs) {
            showToast("已全部删除 \(allIDs.count) \(unitLabel)，移入系统最近删除")
        }
    }

    /// 在相似照片中点击「保留」：保留当前这一张，直接删除同组其余照片；连拍组点击「保留」则标记并看下一张。
    private func handleKeepAction() async {
        stopPlayback()
        playingVideoID = nil
        guard index < items.count else { return }

        if group.kind == .similar && items.count > 1 {
            guard !deleting else {
                withAnimation(.spring()) { dragOffset = .zero }
                return
            }
            deleting = true
            defer { deleting = false }

            let keptItem = items[index]
            let others = items.filter { $0.id != keptItem.id }.map(\.id)
            reviewStore.mark(keptItem.id, groupID: group.id, action: .keep)
            bestID = keptItem.id

            let ok = await vm.deleteAssetsNow(others)
            withAnimation(.spring()) { dragOffset = .zero }
            if ok {
                showToast("已保留此\(unitLabel)，其余 \(others.count) \(unitLabel)已移入最近删除")
            }
            return
        }

        let item = items[index]
        reviewStore.mark(item.id, groupID: group.id, action: .keep)
        withAnimation(.spring()) {
            dragOffset = CGSize(width: 700, height: 0)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            index += 1
            dragOffset = .zero
            if index >= items.count { showSummary = true }
        }
    }

    // MARK: - 并排模式（完整 aspectFit，绝不裁切角落）

    private var gridBody: some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, spacing: 12) {
                ForEach(items) { item in
                    gridCell(item)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private func gridCell(_ item: PhotoItem) -> some View {
        let isSelected = item.id == bestID
        let isInlinePlaying = item.mediaType == .video && playingVideoID == item.id
        return VStack(spacing: 0) {
            // 固定比例外框 + 内嵌 aspectFit，保证看到完整画面而非一个角
            Color.black.opacity(0.92)
                .aspectRatio(0.85, contentMode: .fit)
                .overlay {
                    if isInlinePlaying {
                        CompareInlineVideoPlayer(item: item, library: library)
                    } else {
                        ComparePhotoImage(item: item, library: library, targetDimension: 640, contentMode: .aspectFit)
                            .padding(4)
                            .contentShape(Rectangle())
                            .onTapGesture { bestID = item.id }
                            .onTapGesture(count: 2) {
                                playingVideoID = nil
                                detailInitialID = item.id
                            }
                    }
                }
                .clipped()
                .overlay {
                    if item.mediaType == .video && !isInlinePlaying {
                        Button {
                            stopPlayback()
                            playingVideoID = item.id
                        } label: {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 42))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.55))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isSelected {
                        Label("最佳", systemImage: "star.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.black.opacity(0.88))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color(red: 0.98, green: 0.78, blue: 0.28), in: Capsule())
                            .padding(8)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if item.mediaType == .video && !isInlinePlaying {
                        Button {
                            stopPlayback()
                            playingVideoID = item.id
                        } label: {
                            Label(PhotoThumb.formatDuration(item.duration), systemImage: "play.fill")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(.black.opacity(0.65), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(8)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 6) {
                        if isInlinePlaying {
                            Button {
                                playingVideoID = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                                    .padding(7)
                                    .background(.black.opacity(0.65), in: Circle())
                            }
                            .buttonStyle(.plain)
                        }
                        Button {
                            playingVideoID = nil
                            Task { await sharePhoto(item) }
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(7)
                                .background(.black.opacity(0.6), in: Circle())
                        }
                        Button {
                            playingVideoID = nil
                            detailInitialID = item.id
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(7)
                                .background(.black.opacity(0.6), in: Circle())
                        }
                    }
                    .padding(8)
                }

            HStack(spacing: 8) {
                Button {
                    bestID = item.id
                } label: {
                    Label(isSelected ? "已选保留" : "选为保留", systemImage: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    removeCurrentFromGroup(item)
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(6)
                        .background(Color(.tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("移出本分组")

                Button {
                    Task {
                        if await vm.deleteAssetsNow([item.id]) {
                            showToast("已删除，移入系统最近删除")
                        }
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                        .padding(6)
                        .background(Color.red.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemGroupedBackground))
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(
                    isSelected ? Color(red: 0.98, green: 0.78, blue: 0.28).opacity(0.9) : Color.primary.opacity(0.07),
                    lineWidth: isSelected ? 1.8 : 0.7
                )
        )
        .shadow(color: .black.opacity(0.05), radius: 8, y: 3)
        .contextMenu {
            Button {
                bestID = item.id
            } label: {
                Label("设为保留目标", systemImage: "star")
            }
            Button {
                removeCurrentFromGroup(item)
            } label: {
                Label("移出本分组（不删除）", systemImage: "minus.circle")
            }
            Button {
                Task { await sharePhoto(item) }
            } label: {
                Label("分享", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive) {
                Task {
                    if await vm.deleteAssetsNow([item.id]) {
                        showToast("已删除，移入系统最近删除")
                    }
                }
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    // MARK: - 底部操作栏

    private var bottomDock: some View {
        Group {
            if mode == .stack {
                HStack(spacing: 14) {
                    Button {
                        Task { await deleteCurrent() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "trash")
                            Text("删除此\(unitLabel)")
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .foregroundStyle(.red)
                        .background(Color.red.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(index >= items.count || deleting)

                    let currentItem = items[safe: index]
                    let currentIsVideo = currentItem?.mediaType == .video
                    let currentPlayingVideo = currentIsVideo && playingVideoID == currentItem?.id
                    Button {
                        if let currentItem, currentIsVideo {
                            stopPlayback()
                            playingVideoID = (playingVideoID == currentItem.id) ? nil : currentItem.id
                        } else {
                            togglePlayback()
                        }
                    } label: {
                        let active = currentIsVideo ? currentPlayingVideo : isPlaying
                        Image(systemName: active ? "pause.fill" : "play.fill")
                            .font(.subheadline.weight(.bold))
                            .frame(width: 46, height: 44)
                            .foregroundStyle(active ? .white : .primary)
                            .background(active ? Color.orange : Color(.tertiarySystemFill), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(currentIsVideo ? (currentItem == nil || deleting) : (items.count < 2))

                    Button {
                        Task { await handleKeepAction() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                            Text(group.kind == .similar && items.count > 1 ? "保留此\(unitLabel)删其余" : "保留")
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .foregroundStyle(.white)
                        .background(Color.green, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(index >= items.count || deleting)
                }
                .padding(10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
            } else {
                HStack(spacing: 10) {
                    Button(role: .destructive) {
                        Task { await deleteAllInGroup() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "trash")
                            Text("全部删除")
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .foregroundStyle(.red)
                        .background(Color.red.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(items.isEmpty || deleting)

                    Button {
                        Task { await keepBestAndDeleteOthers() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                            Text("保留选中，删其余 \(max(0, items.count - 1)) \(unitLabel)")
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .clipShape(Capsule())
                    .disabled(items.count < 2 || bestID == nil || deleting)

                    if group.kind == .burst {
                        Button("完成") { showSummary = true }
                            .buttonStyle(.bordered)
                            .clipShape(Capsule())
                    }
                }
                .padding(.horizontal, 6)
            }
        }
        .padding(.horizontal, 14)
    }

    private func keepBestAndDeleteOthers() async {
        stopPlayback()
        playingVideoID = nil
        guard let bestID else { return }
        let toDelete = items.filter { $0.id != bestID }.map(\.id)
        guard !toDelete.isEmpty else { return }
        reviewStore.mark(bestID, groupID: group.id, action: .keep)
        deleting = true
        defer { deleting = false }
        if await vm.deleteAssetsNow(toDelete) {
            showToast("已删除 \(toDelete.count) \(unitLabel)，保留选定项")
        }
    }

    // MARK: - 汇总

    private var summaryView: some View {
        let kept = items.filter { reviewStore.action(for: $0.id) == .keep }.count
        return VStack(spacing: 16) {
            Text("本组处理完成").font(.title3.bold())
            Text("当前剩余 \(items.count) 张 · 已标记保留 \(kept) 张")
                .foregroundStyle(.secondary)
            Text("已删除的照片已进入 iOS「照片 → 最近删除」，30 天内可恢复。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("完成") { showSummary = false }
                .buttonStyle(.borderedProminent)
                .clipShape(Capsule())
        }
        .padding(24)
        .presentationDetents([.height(220)])
    }

    // MARK: - 卡片 & 提示

    private func card(_ item: PhotoItem) -> some View {
        let isInlinePlaying = item.mediaType == .video && playingVideoID == item.id
        return ZStack(alignment: .topLeading) {
            Color.black
            if isInlinePlaying {
                CompareInlineVideoPlayer(item: item, library: library)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ComparePhotoImage(item: item, library: library, targetDimension: 2400, contentMode: .aspectFit)
                    .scaleEffect(item.id == items[safe: index]?.id ? cardScale : 1.0)
                    .offset(item.id == items[safe: index]?.id ? cardPanOffset : .zero)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .allowsHitTesting(false)

                if item.mediaType == .video {
                    Button {
                        stopPlayback()
                        resetCardZoom()
                        playingVideoID = item.id
                    } label: {
                        VStack(spacing: 8) {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 62))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.55))
                            Text("点击播放 · \(PhotoThumb.formatDuration(item.duration))")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(.black.opacity(0.6), in: Capsule())
                        }
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
            }

            if item.id == bestID {
                Label("推荐最佳", systemImage: "star.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.black.opacity(0.88))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color(red: 0.98, green: 0.78, blue: 0.28), in: Capsule())
                    .padding(12)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if item.mediaType == .video && !isInlinePlaying {
                Button {
                    stopPlayback()
                    resetCardZoom()
                    playingVideoID = item.id
                } label: {
                    Label("播放视频 · \(PhotoThumb.formatDuration(item.duration))", systemImage: "play.fill")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.black.opacity(0.65), in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(12)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(
                    item.id == bestID ? Color(red: 0.98, green: 0.78, blue: 0.28).opacity(0.65) : Color.white.opacity(0.1),
                    lineWidth: item.id == bestID ? 1.6 : 0.7
                )
        )
        .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
    }

    private func sharePhoto(_ item: PhotoItem) async {
        guard !preparingShare else { return }
        preparingShare = true
        defer { preparingShare = false }
        if let payload = await library.prepareSharePayload(for: [item]) {
            sharePayload = payload
        } else {
            showToast("导出分享文件失败")
        }
    }

    private func showToast(_ text: String) {
        withAnimation { statusToast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if statusToast == text {
                withAnimation { statusToast = nil }
            }
        }
    }

    @ViewBuilder
    private var toastView: some View {
        if let text = statusToast {
            FloatingToastPill(text: text)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: - 高清对比图内存缓存与预加载（切换对比无闪烁）

@MainActor
private final class CompareImageCache {
    static let shared = CompareImageCache()

    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 20
        c.totalCostLimit = 96 * 1024 * 1024
        return c
    }()
    private var inflightKeys: Set<String> = []

    func image(for id: String, dimension: CGFloat) -> UIImage? {
        cache.object(forKey: key(id, dimension))
    }

    func store(_ img: UIImage, id: String, dimension: CGFloat) {
        let bytes = Int(img.size.width * img.scale * img.size.height * img.scale * 4)
        cache.setObject(img, forKey: key(id, dimension), cost: max(bytes, 1))
    }

    func prefetch(items: [PhotoItem], library: PhotoLibraryService, targetDimension: CGFloat) {
        for item in items {
            let k = "\(item.id)-\(Int(targetDimension))"
            if cache.object(forKey: k as NSString) != nil || inflightKeys.contains(k) {
                continue
            }
            inflightKeys.insert(k)
            let targetID = item.id
            library.requestImage(
                for: item.asset,
                targetSize: CGSize(width: targetDimension, height: targetDimension),
                contentMode: .aspectFit,
                fastDelivery: false
            ) { img in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self.inflightKeys.remove(k)
                        if let img {
                            self.store(img, id: targetID, dimension: targetDimension)
                        }
                    }
                } else {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self.inflightKeys.remove(k)
                            if let img {
                                self.store(img, id: targetID, dimension: targetDimension)
                            }
                        }
                    }
                }
            }
        }
    }

    private func key(_ id: String, _ dimension: CGFloat) -> NSString {
        "\(id)-\(Int(dimension))" as NSString
    }
}

// MARK: - 高清对比图组件（显式约束尺寸，防止 scaledToFit/Fill 越界）

private struct ComparePhotoImage: View, Equatable {
    let item: PhotoItem
    let library: PhotoLibraryService
    let targetDimension: CGFloat
    let contentMode: PHImageContentMode

    static func == (lhs: ComparePhotoImage, rhs: ComparePhotoImage) -> Bool {
        lhs.item.id == rhs.item.id &&
        lhs.targetDimension == rhs.targetDimension &&
        lhs.contentMode == rhs.contentMode
    }

    @State private var image: UIImage?
    @State private var loadedID: String?

    private var displayedImage: UIImage? {
        if loadedID == item.id, let image {
            return image
        }
        return CompareImageCache.shared.image(for: item.id, dimension: targetDimension)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let resolved = displayedImage {
                    if contentMode == .aspectFill {
                        Image(uiImage: resolved)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    } else {
                        Image(uiImage: resolved)
                            .resizable()
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                } else {
                    Color.clear
                        .overlay(ProgressView().tint(.secondary))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .task(id: item.id) {
            loadHighRes()
        }
    }

    private func loadHighRes() {
        let targetID = item.id
        if let cached = CompareImageCache.shared.image(for: targetID, dimension: targetDimension) {
            image = cached
            loadedID = targetID
            return
        }
        if loadedID == targetID && image != nil { return }

        image = nil
        loadedID = nil

        library.requestImage(
            for: item.asset,
            targetSize: CGSize(width: 480, height: 480),
            contentMode: contentMode,
            fastDelivery: true
        ) { img in
            let applyPreview = { @MainActor in
                if let img, targetID == self.item.id,
                   self.loadedID != targetID,
                   CompareImageCache.shared.image(for: targetID, dimension: targetDimension) == nil {
                    self.image = img
                    self.loadedID = targetID
                }
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated { applyPreview() }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { applyPreview() }
                }
            }
        }

        library.requestImage(
            for: item.asset,
            targetSize: CGSize(width: targetDimension, height: targetDimension),
            contentMode: contentMode,
            fastDelivery: false
        ) { img in
            let applyFull = { @MainActor in
                if let img {
                    CompareImageCache.shared.store(img, id: targetID, dimension: targetDimension)
                    if targetID == self.item.id {
                        self.image = img
                        self.loadedID = targetID
                    }
                }
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated { applyFull() }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { applyFull() }
                }
            }
        }
    }
}

// MARK: - 内联视频播放器（相似视频直接在对比卡片/网格内播放）

private struct CompareInlineVideoPlayer: UIViewControllerRepresentable {
    let item: PhotoItem
    let library: PhotoLibraryService

    func makeUIViewController(context: Context) -> InlineVideoPlayerController {
        InlineVideoPlayerController(item: item, library: library)
    }

    func updateUIViewController(_ uiViewController: InlineVideoPlayerController, context: Context) {
        uiViewController.update(item: item, library: library)
    }

    static func dismantleUIViewController(_ uiViewController: InlineVideoPlayerController, coordinator: ()) {
        uiViewController.teardown()
    }
}

private final class InlineVideoPlayerController: UIViewController {
    private var item: PhotoItem
    private var library: PhotoLibraryService
    private let spinner = UIActivityIndicatorView(style: .large)
    private var errorLabel: UILabel?
    private var playerController: AVPlayerViewController?
    private var loadTask: Task<Void, Never>?

    init(item: PhotoItem, library: PhotoLibraryService) {
        self.item = item
        self.library = library
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
        playerController?.player?.pause()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        spinner.color = .white
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        loadVideo()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let playerView = playerController?.view, playerView.frame != view.bounds {
            playerView.frame = view.bounds
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        playerController?.player?.pause()
    }

    func update(item: PhotoItem, library: PhotoLibraryService) {
        guard item.id != self.item.id else { return }
        self.item = item
        self.library = library
        loadVideo()
    }

    func teardown() {
        loadTask?.cancel()
        loadTask = nil
        playerController?.player?.pause()
        playerController?.player = nil
        playerController?.willMove(toParent: nil)
        playerController?.view.removeFromSuperview()
        playerController?.removeFromParent()
        playerController = nil
    }

    private func loadVideo() {
        teardown()
        errorLabel?.isHidden = true
        spinner.startAnimating()

        let targetID = item.id
        let asset = item.asset
        let lib = library
        loadTask = Task { [weak self] in
            let playerItem = await lib.requestPlayerItem(for: asset)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.item.id == targetID else { return }
                self.spinner.stopAnimating()
                guard let playerItem else {
                    self.showError()
                    return
                }
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                try? AVAudioSession.sharedInstance().setActive(true)
                let avVC = AVPlayerViewController()
                let player = AVPlayer(playerItem: playerItem)
                avVC.player = player
                avVC.showsPlaybackControls = true
                avVC.allowsPictureInPicturePlayback = false
                avVC.videoGravity = .resizeAspect
                self.addChild(avVC)
                avVC.view.frame = self.view.bounds
                avVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                self.view.insertSubview(avVC.view, at: 0)
                avVC.didMove(toParent: self)
                self.playerController = avVC
                player.play()
            }
        }
    }

    private func showError() {
        if errorLabel == nil {
            let label = UILabel()
            label.text = "无法加载该视频（可能位于 iCloud 或格式受限）"
            label.font = .preferredFont(forTextStyle: .footnote)
            label.textColor = .white
            label.backgroundColor = UIColor.black.withAlphaComponent(0.7)
            label.textAlignment = .center
            label.numberOfLines = 2
            label.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                label.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32)
            ])
            errorLabel = label
        }
        errorLabel?.isHidden = false
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
