import SwiftUI
import Photos
import UIKit
import AVKit
import AVFoundation

/// 照片/视频全屏浏览页：
/// 采用 UIPageViewController + UIScrollView 实现与 iOS 原生「照片」一致的左右滑动切图与双指/双击缩放，
/// 删除仅触发一次 iOS 系统确认框。
struct PhotoDetailView: View {
    let items: [PhotoItem]
    let initialID: String
    let library: PhotoLibraryService
    var preserveZoomWhenSwitching: Bool = false
    var onDelete: ((String) async -> Bool)?

    @State private var localItems: [PhotoItem]
    @State private var currentID: String
    @State private var currentZoomScale: CGFloat = 1.0
    @State private var resetZoomToken = 0
    @State private var deleting = false
    @State private var preparingShare = false
    @State private var sharePayload: SharePayload?
    @Environment(\.dismiss) private var dismiss

    init(
        items: [PhotoItem],
        initialID: String,
        library: PhotoLibraryService,
        preserveZoomWhenSwitching: Bool = false,
        onDelete: ((String) async -> Bool)? = nil
    ) {
        self.items = items
        self.initialID = initialID
        self.library = library
        self.preserveZoomWhenSwitching = preserveZoomWhenSwitching
        self.onDelete = onDelete
        _localItems = State(initialValue: items)
        _currentID = State(initialValue: initialID)
    }

    init(
        item: PhotoItem,
        library: PhotoLibraryService,
        onDelete: (() async -> Bool)? = nil
    ) {
        self.init(
            items: [item],
            initialID: item.id,
            library: library,
            preserveZoomWhenSwitching: false,
            onDelete: onDelete.map { handler in
                { _ in await handler() }
            }
        )
    }

    private var currentIndex: Int {
        localItems.firstIndex(where: { $0.id == currentID }) ?? 0
    }

    private var currentItem: PhotoItem? {
        localItems.first(where: { $0.id == currentID }) ?? localItems.first
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if localItems.isEmpty {
                ProgressView().tint(.white)
            } else {
                PhotoPagerRepresentable(
                    items: localItems,
                    currentID: $currentID,
                    currentZoomScale: $currentZoomScale,
                    resetZoomToken: resetZoomToken,
                    preserveZoomWhenSwitching: preserveZoomWhenSwitching,
                    library: library
                )
                .ignoresSafeArea()
            }
        }
        .safeAreaInset(edge: .bottom) {
            if localItems.count > 1 && (preserveZoomWhenSwitching || currentZoomScale > 1.02) {
                HStack(spacing: 14) {
                    Button {
                        switchRelative(by: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.subheadline.weight(.bold))
                            .frame(width: 34, height: 34)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(currentIndex <= 0)
                    .opacity(currentIndex <= 0 ? 0.35 : 1)

                    if currentZoomScale > 1.02 {
                        Button {
                            resetZoomToken += 1
                        } label: {
                            Text(String(format: "%d / %d · %.1f× 还原", currentIndex + 1, localItems.count, currentZoomScale))
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.white.opacity(0.16), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text("\(currentIndex + 1) / \(localItems.count)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .frame(minWidth: 48)
                    }

                    Button {
                        switchRelative(by: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.bold))
                            .frame(width: 34, height: 34)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(currentIndex >= localItems.count - 1)
                    .opacity(currentIndex >= localItems.count - 1 ? 0.35 : 1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(.ultraThinMaterial, in: Capsule())
                .environment(\.colorScheme, .dark)
                .padding(.bottom, 10)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    if let date = currentItem?.creationDate {
                        Text(date, style: .date)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    if localItems.count > 1 {
                        Text("\(currentIndex + 1) / \(localItems.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                    } else if let date = currentItem?.creationDate {
                        Text(date, style: .time)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
            }

            if let item = currentItem {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task { await prepareShare(for: item) }
                    } label: {
                        if preparingShare {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                                .foregroundStyle(.white)
                        }
                    }
                    .disabled(preparingShare || deleting)

                    if onDelete != nil {
                        Button(role: .destructive) {
                            Task { await performDelete() }
                        } label: {
                            if deleting {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "trash")
                                    .foregroundStyle(.red)
                            }
                        }
                        .disabled(deleting || preparingShare)
                    }
                }
            }
        }
        .sheet(item: $sharePayload) { payload in
            ShareSheet(payload: payload)
        }
    }

    private func switchRelative(by delta: Int) {
        let next = currentIndex + delta
        guard localItems.indices.contains(next) else { return }
        currentID = localItems[next].id
    }

    private func prepareShare(for item: PhotoItem) async {
        preparingShare = true
        defer { preparingShare = false }
        sharePayload = await library.prepareSharePayload(for: [item])
    }

    private func performDelete() async {
        guard let onDelete, let target = currentItem else { return }
        deleting = true
        defer { deleting = false }
        let ok = await onDelete(target.id)
        guard ok else { return }

        let oldIdx = currentIndex
        localItems.removeAll { $0.id == target.id }
        if localItems.isEmpty {
            dismiss()
        } else {
            let nextIdx = min(oldIdx, localItems.count - 1)
            currentID = localItems[nextIdx].id
        }
    }
}

// MARK: - UIPageViewController 包装（懒加载相邻页，顺滑左右滑动）

private struct PhotoPagerRepresentable: UIViewControllerRepresentable {
    let items: [PhotoItem]
    @Binding var currentID: String
    @Binding var currentZoomScale: CGFloat
    let resetZoomToken: Int
    let preserveZoomWhenSwitching: Bool
    let library: PhotoLibraryService

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let pager = UIPageViewController(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal,
            options: [.interPageSpacing: 20]
        )
        pager.view.backgroundColor = .black
        pager.view.clipsToBounds = true
        pager.dataSource = context.coordinator
        pager.delegate = context.coordinator
        context.coordinator.pager = pager
        context.coordinator.lastResetZoomToken = resetZoomToken

        context.coordinator.items = items
        if let startVC = context.coordinator.makePage(forID: currentID) {
            pager.setViewControllers([startVC], direction: .forward, animated: false)
        }
        return pager
    }

    func updateUIViewController(_ pager: UIPageViewController, context: Context) {
        context.coordinator.parent = self
        context.coordinator.pager = pager
        let itemsChanged = context.coordinator.items != items
        context.coordinator.items = items

        if context.coordinator.lastResetZoomToken != resetZoomToken {
            context.coordinator.lastResetZoomToken = resetZoomToken
            context.coordinator.clearLockedViewport()
            if let currentVC = pager.viewControllers?.first as? PhotoPageViewController {
                currentVC.resetZoom(animated: true)
            }
            context.coordinator.setPagerScrollEnabled(true)
        }

        let currentVC = pager.viewControllers?.first as? PhotoPageViewController
        let displayedID = currentVC?.item.id
        if displayedID != currentID || itemsChanged {
            let shouldPreserve = preserveZoomWhenSwitching || (currentVC?.isZoomed ?? false)
            let carriedState: (scale: CGFloat, focus: CGPoint)? = shouldPreserve
                ? context.coordinator.capturedZoomState(from: currentVC)
                : nil

            if !shouldPreserve {
                context.coordinator.clearLockedViewport()
            }

            if let targetVC = context.coordinator.makePage(forID: currentID, initialZoom: carriedState) {
                pager.setViewControllers([targetVC], direction: .forward, animated: false)
                let zoomed = (carriedState?.scale ?? 1.0) > 1.02
                context.coordinator.setPagerScrollEnabled(!zoomed)
                DispatchQueue.main.async {
                    currentZoomScale = carriedState?.scale ?? 1.0
                }
            }
        }
    }

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: PhotoPagerRepresentable
        var items: [PhotoItem] = []
        weak var pager: UIPageViewController?
        var lastResetZoomToken: Int = 0
        var lockedZoomScale: CGFloat = 1.0
        var lockedFocusPoint: CGPoint = CGPoint(x: 0.5, y: 0.5)

        init(parent: PhotoPagerRepresentable) {
            self.parent = parent
        }

        func clearLockedViewport() {
            lockedZoomScale = 1.0
            lockedFocusPoint = CGPoint(x: 0.5, y: 0.5)
        }

        func capturedZoomState(from currentVC: PhotoPageViewController?) -> (scale: CGFloat, focus: CGPoint)? {
            if let live = currentVC?.currentZoomState(), live.scale > 1.02 {
                lockedZoomScale = live.scale
                lockedFocusPoint = live.focus
                return live
            }
            if lockedZoomScale > 1.02 {
                return (lockedZoomScale, lockedFocusPoint)
            }
            return nil
        }

        private func buildPage(
            for item: PhotoItem,
            initialZoom: (scale: CGFloat, focus: CGPoint)? = nil
        ) -> PhotoPageViewController {
            let vc = PhotoPageViewController(
                item: item,
                library: parent.library,
                initialZoomState: initialZoom
            )
            vc.onViewportChanged = { [weak self, weak vc] scale, focus in
                guard let self, let vc,
                      (self.pager?.viewControllers?.first as? PhotoPageViewController) === vc else {
                    return
                }
                let isZoomed = scale > 1.02
                self.setPagerScrollEnabled(!isZoomed)
                if isZoomed {
                    self.lockedZoomScale = scale
                    self.lockedFocusPoint = focus
                } else {
                    self.clearLockedViewport()
                }
                if abs(self.parent.currentZoomScale - scale) > 0.01 {
                    DispatchQueue.main.async {
                        self.parent.currentZoomScale = scale
                    }
                }
            }
            return vc
        }

        func makePage(
            forID id: String,
            initialZoom: (scale: CGFloat, focus: CGPoint)? = nil
        ) -> PhotoPageViewController? {
            guard let item = items.first(where: { $0.id == id }) ?? items.first else { return nil }
            return buildPage(for: item, initialZoom: initialZoom)
        }

        func setPagerScrollEnabled(_ enabled: Bool) {
            guard let pager else { return }
            for subview in pager.view.subviews {
                if let scroll = subview as? UIScrollView {
                    scroll.isScrollEnabled = enabled
                }
            }
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            guard let vc = viewController as? PhotoPageViewController,
                  let idx = items.firstIndex(where: { $0.id == vc.item.id }),
                  idx > 0 else {
                return nil
            }
            return buildPage(for: items[idx - 1])
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            guard let vc = viewController as? PhotoPageViewController,
                  let idx = items.firstIndex(where: { $0.id == vc.item.id }),
                  idx + 1 < items.count else {
                return nil
            }
            return buildPage(for: items[idx + 1])
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            guard completed,
                  let current = pageViewController.viewControllers?.first as? PhotoPageViewController else {
                return
            }
            let zoomed = current.isZoomed
            setPagerScrollEnabled(!zoomed)
            if !zoomed {
                clearLockedViewport()
            }
            DispatchQueue.main.async {
                self.parent.currentZoomScale = current.currentZoomScaleValue
                if self.parent.currentID != current.item.id {
                    self.parent.currentID = current.item.id
                }
            }
        }
    }
}

// MARK: - 单页 UIKit 缩放/视频控制器

private final class PhotoPageViewController: UIViewController, UIScrollViewDelegate {
    let item: PhotoItem
    private let library: PhotoLibraryService
    var onViewportChanged: ((CGFloat, CGPoint) -> Void)?

    var isZoomed: Bool {
        item.mediaType != .video && scrollView.zoomScale > 1.02
    }

    var currentZoomScaleValue: CGFloat {
        item.mediaType == .video ? 1.0 : scrollView.zoomScale
    }

    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private var playerController: AVPlayerViewController?
    private var videoErrorLabel: UILabel?
    private var isVisibleOnScreen = false
    private var previewReqID: PHImageRequestID?
    private var fullReqID: PHImageRequestID?
    private var videoTask: Task<Void, Never>?
    private var lastLayoutBoundsSize: CGSize = .zero
    private var pendingInitialZoom: (scale: CGFloat, focus: CGPoint)?
    private var isRestoringOrTearingDown = false

    init(
        item: PhotoItem,
        library: PhotoLibraryService,
        initialZoomState: (scale: CGFloat, focus: CGPoint)? = nil
    ) {
        self.item = item
        self.library = library
        self.pendingInitialZoom = initialZoomState
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func resetZoom(animated: Bool) {
        guard item.mediaType != .video else { return }
        scrollView.setZoomScale(1.0, animated: animated)
    }

    func currentZoomState() -> (scale: CGFloat, focus: CGPoint)? {
        guard item.mediaType != .video else { return nil }
        let focus = CompareZoomMath.normalizedFocusPoint(
            contentOffset: scrollView.contentOffset,
            scrollSize: scrollView.bounds.size,
            contentSize: scrollView.contentSize
        )
        return (scrollView.zoomScale, focus)
    }

    deinit {
        cancelRequests()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true

        spinner.color = .white
        spinner.translatesAutoresizingMaskIntoConstraints = false

        if item.mediaType == .video {
            setupVideoUI()
        } else {
            setupPhotoUI()
        }

        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        spinner.startAnimating()

        loadMedia()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isVisibleOnScreen = true
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isVisibleOnScreen = true
        if item.mediaType == .video, let player = playerController?.player, player.timeControlStatus != .playing {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            player.play()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if item.mediaType == .video {
            if let playerView = playerController?.view, playerView.frame != view.bounds {
                playerView.frame = view.bounds
            }
            return
        }
        if scrollView.frame != view.bounds {
            scrollView.frame = view.bounds
        }
        let currentSize = scrollView.bounds.size
        if currentSize != .zero && (currentSize != lastLayoutBoundsSize || scrollView.zoomScale <= 1.01) {
            lastLayoutBoundsSize = currentSize
            updateImageFrameForCurrentBounds()
        }
    }

    private func updateImageFrameForCurrentBounds() {
        let viewSize = scrollView.bounds.size
        guard viewSize.width > 0, viewSize.height > 0 else { return }

        let imageSize = imageView.image?.size ?? .zero
        let fitSize = CompareZoomMath.aspectFitSize(imageSize: imageSize, in: viewSize)

        // 若存在切图继承的缩放状态，等首张图像就绪且视口非零时恢复相同倍率与焦点位置
        if imageView.image != nil, let target = pendingInitialZoom {
            pendingInitialZoom = nil
            isRestoringOrTearingDown = true
            defer {
                isRestoringOrTearingDown = false
                reportViewportIfActive()
            }

            scrollView.zoomScale = 1.0
            imageView.bounds = CGRect(origin: .zero, size: fitSize)
            imageView.center = CGPoint(x: fitSize.width / 2, y: fitSize.height / 2)
            scrollView.contentSize = fitSize

            let clampedScale = min(max(target.scale, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
            scrollView.zoomScale = clampedScale
            updateCenterInsets()

            let targetOffset = CompareZoomMath.contentOffset(
                forNormalizedFocus: target.focus,
                scrollSize: viewSize,
                contentSize: scrollView.contentSize,
                contentInset: scrollView.contentInset
            )
            scrollView.setContentOffset(targetOffset, animated: false)
            return
        }

        // 在 zoomScale > 1 时使用 bounds/center 更新，避免在非 identity transform 下改 frame 破坏缩放与平移
        let zoom = max(1.0, scrollView.zoomScale)
        if zoom <= 1.01 {
            scrollView.zoomScale = 1.0
            imageView.bounds = CGRect(origin: .zero, size: fitSize)
            imageView.center = CGPoint(x: fitSize.width / 2, y: fitSize.height / 2)
            scrollView.contentSize = fitSize
            updateCenterInsets()
        } else {
            let prevOffset = scrollView.contentOffset
            let scaled = CGSize(width: fitSize.width * zoom, height: fitSize.height * zoom)
            imageView.bounds = CGRect(origin: .zero, size: fitSize)
            imageView.center = CGPoint(x: scaled.width / 2, y: scaled.height / 2)
            scrollView.contentSize = scaled
            updateCenterInsets()
            scrollView.contentOffset = prevOffset
        }
        reportViewportIfActive()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisibleOnScreen = false
        playerController?.player?.pause()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isRestoringOrTearingDown = true
        if scrollView.zoomScale != 1.0 {
            scrollView.setZoomScale(1.0, animated: false)
        }
        isRestoringOrTearingDown = false
    }

    private func setupPhotoUI() {
        scrollView.frame = view.bounds
        scrollView.clipsToBounds = true
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 5.0
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.bouncesZoom = true
        scrollView.bounces = true
        scrollView.alwaysBounceHorizontal = false
        scrollView.alwaysBounceVertical = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.panGestureRecognizer.minimumNumberOfTouches = 1
        scrollView.decelerationRate = .normal

        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .black
        scrollView.addSubview(imageView)
        view.addSubview(scrollView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
    }

    private func setupVideoUI() {
        imageView.frame = view.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .black
        view.addSubview(imageView)
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.05 {
            scrollView.setZoomScale(1.0, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let targetScale: CGFloat = 2.6
            let w = scrollView.bounds.width / targetScale
            let h = scrollView.bounds.height / targetScale
            let originX = max(0, min(point.x - w / 2, max(0, imageView.bounds.width - w)))
            let originY = max(0, min(point.y - h / 2, max(0, imageView.bounds.height - h)))
            let rect = CGRect(x: originX, y: originY, width: w, height: h)
            scrollView.zoom(to: rect, animated: true)
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updateCenterInsets()
        reportViewportIfActive()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.zoomScale > 1.02 else { return }
        reportViewportIfActive()
    }

    private func updateCenterInsets() {
        // 缩放后让图片始终居中——同时当放大后超出可视区时允许自由上下左右平移浏览
        let imageViewSize = imageView.frame.size
        let scrollSize = scrollView.bounds.size

        let verticalPadding = max(0, (scrollSize.height - imageViewSize.height) / 2)
        let horizontalPadding = max(0, (scrollSize.width - imageViewSize.width) / 2)

        scrollView.contentInset = UIEdgeInsets(
            top: verticalPadding,
            left: horizontalPadding,
            bottom: verticalPadding,
            right: horizontalPadding
        )
    }

    private func reportViewportIfActive() {
        guard !isRestoringOrTearingDown, pendingInitialZoom == nil, item.mediaType != .video else { return }
        let focus = CompareZoomMath.normalizedFocusPoint(
            contentOffset: scrollView.contentOffset,
            scrollSize: scrollView.bounds.size,
            contentSize: scrollView.contentSize
        )
        onViewportChanged?(scrollView.zoomScale, focus)
    }

    private func loadMedia() {
        let previewSize = CGSize(width: 720, height: 720)
        previewReqID = library.requestImage(
            for: item.asset,
            targetSize: previewSize,
            contentMode: .aspectFit,
            fastDelivery: true
        ) { [weak self] img in
            guard let img else { return }
            let apply = { @MainActor in
                guard let self else { return }
                if self.imageView.image == nil {
                    self.imageView.image = img
                    if self.item.mediaType != .video {
                        self.spinner.stopAnimating()
                    }
                    self.updateImageFrameForCurrentBounds()
                }
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated { apply() }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { apply() }
                }
            }
        }

        if item.mediaType == .video {
            videoTask = Task { [weak self] in
                guard let self else { return }
                let playerItem = await self.library.requestPlayerItem(for: self.item.asset)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.spinner.stopAnimating()
                    guard let playerItem else {
                        self.showVideoUnavailable()
                        return
                    }
                    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                    try? AVAudioSession.sharedInstance().setActive(true)
                    let avVC = AVPlayerViewController()
                    let player = AVPlayer(playerItem: playerItem)
                    avVC.player = player
                    avVC.showsPlaybackControls = true
                    avVC.videoGravity = .resizeAspect
                    self.addChild(avVC)
                    avVC.view.frame = self.view.bounds
                    avVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    self.view.addSubview(avVC.view)
                    avVC.didMove(toParent: self)
                    self.playerController = avVC
                    if self.isVisibleOnScreen {
                        player.play()
                    }
                }
            }
        } else {
            fullReqID = library.requestImage(
                for: item.asset,
                targetSize: PHImageManagerMaximumSize,
                contentMode: .aspectFit,
                fastDelivery: false
            ) { [weak self] img in
                guard let img else { return }
                let apply = { @MainActor in
                    guard let self else { return }
                    self.imageView.image = img
                    self.spinner.stopAnimating()
                    self.updateImageFrameForCurrentBounds()
                }
                if Thread.isMainThread {
                    MainActor.assumeIsolated { apply() }
                } else {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { apply() }
                    }
                }
            }
        }
    }

    private func showVideoUnavailable() {
        guard videoErrorLabel == nil else { return }
        let label = UILabel()
        label.text = "无法加载该视频（可能位于 iCloud 或格式受限）"
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        label.textAlignment = .center
        label.numberOfLines = 2
        label.layer.cornerRadius = 12
        label.layer.masksToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48)
        ])
        videoErrorLabel = label
    }

    private func cancelRequests() {
        if let id = previewReqID { library.cancelImageRequest(id) }
        if let id = fullReqID { library.cancelImageRequest(id) }
        videoTask?.cancel()
    }
}
