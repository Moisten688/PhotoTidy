import SwiftUI
import Photos
import UIKit

/// 统一视觉组件库（Apple Photos / Studio 极简精致风格，自动适配浅色与深色模式）。

struct StudioCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 20

    func body(content: Content) -> some View {
        content
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.primary.opacity(0.07), lineWidth: 0.6)
            )
    }
}

extension View {
    func studioCard(cornerRadius: CGFloat = 20) -> some View {
        modifier(StudioCardModifier(cornerRadius: cornerRadius))
    }
}

/// 高清封面缩略图加载器（支持自定义目标尺寸，保证大卡片与头像清晰锐利）。
struct CoverThumbView: View {
    let item: PhotoItem
    let library: PhotoLibraryService
    var targetPixelSize: CGFloat = 480
    var showVideoBadge: Bool = false

    @State private var image: UIImage?
    @State private var requestID: PHImageRequestID?
    @State private var loadedID: String?

    private var targetCGSize: CGSize {
        CGSize(width: targetPixelSize, height: targetPixelSize)
    }

    var body: some View {
        let displayed = (loadedID == item.id ? image : nil)
            ?? library.cachedThumbnail(for: item.id, targetSize: targetCGSize)
        Color(.tertiarySystemFill)
            .overlay {
                if let displayed {
                    Image(uiImage: displayed)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                if showVideoBadge && item.mediaType == .video {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 8, weight: .bold))
                        Text(PhotoThumb.formatDuration(item.duration))
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.62), in: Capsule())
                    .padding(6)
                }
            }
            .onAppear { load() }
            .onChange(of: item.id) { _, _ in
                cancel()
                load()
            }
            .onDisappear { cancel() }
    }

    private func load() {
        let targetID = item.id
        let size = targetCGSize
        if let cached = library.cachedThumbnail(for: targetID, targetSize: size) {
            if loadedID != targetID || image !== cached {
                image = cached
                loadedID = targetID
            }
            return
        }
        if loadedID != targetID {
            image = nil
        }
        requestID = library.requestCachedThumbnail(
            for: item.asset,
            targetSize: size,
            contentMode: .aspectFill
        ) { img in
            if targetID == self.item.id {
                self.image = img
                self.loadedID = targetID
            }
        }
    }

    private func cancel() {
        if let id = requestID {
            library.cancelImageRequest(id)
            requestID = nil
        }
    }
}

/// 多图拼贴缩略图条（用于相似照片与相似视频分组，一眼辨别同组内容）。
struct CollagePreviewStrip: View {
    let items: [PhotoItem]
    let library: PhotoLibraryService
    var showVideoBadges: Bool = false
    var maxItems: Int = 3

    var body: some View {
        let previewItems = Array(items.prefix(maxItems))
        HStack(spacing: 2.5) {
            ForEach(previewItems) { item in
                CoverThumbView(
                    item: item,
                    library: library,
                    targetPixelSize: 280,
                    showVideoBadge: showVideoBadges
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if previewItems.count < 2 {
                Color(.tertiarySystemFill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// Apple Photos 风格大号栏目标题栏。
struct EditorialSectionHeader<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let icon: String
    let accent: Color
    @ViewBuilder var trailing: () -> Trailing

    init(
        _ title: String,
        subtitle: String? = nil,
        icon: String,
        accent: Color,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.accent = accent
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accent)
                Text(title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)
            }
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(.tertiarySystemFill), in: Capsule())
            }
            Spacer()
            trailing()
        }
    }
}

/// 统一顶部毛玻璃轻提示胶囊。
struct FloatingToastPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.1), radius: 10, y: 4)
            .padding(.top, 8)
    }
}

/// 选择要合并的另一组相似照片弹窗（SmartView / ReviewView / CompareView 复用）。
struct MergeSimilarGroupSheet: View {
    let sourceGroup: PhotoGroup
    let candidates: [PhotoGroup]
    let library: PhotoLibraryService
    let onSelectTarget: (PhotoGroup) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("当前分组")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        VStack(spacing: 0) {
                            CollagePreviewStrip(items: sourceGroup.items, library: library, maxItems: 3)
                                .frame(height: 84)
                                .clipped()
                            HStack {
                                Text(sourceGroup.title)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(sourceGroup.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                        }
                        .studioCard(cornerRadius: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("选择要合并到一起的相似照片组")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        if candidates.isEmpty {
                            Text("暂无其他可合并的相似照片组")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 28)
                                .studioCard(cornerRadius: 16)
                        } else {
                            ForEach(candidates) { target in
                                let mergedCount = Set(sourceGroup.items.map(\.id))
                                    .union(target.items.map(\.id))
                                    .count
                                Button {
                                    onSelectTarget(target)
                                    dismiss()
                                } label: {
                                    VStack(spacing: 0) {
                                        CollagePreviewStrip(items: target.items, library: library, maxItems: 3)
                                            .frame(height: 84)
                                            .clipped()
                                        HStack(spacing: 8) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(target.title)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                Text("\(target.subtitle) · 合并后共 \(mergedCount) 张")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Label("合并", systemImage: "arrow.triangle.merge")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.blue)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
                                                .background(Color.blue.opacity(0.12), in: Capsule())
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 9)
                                    }
                                    .studioCard(cornerRadius: 16)
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("合并相似照片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

/// 多选合并相似照片组的底部悬浮工具栏。
struct MergeSelectionBottomBar: View {
    let selectedCount: Int
    let onCancel: () -> Void
    let onMerge: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button("取消", action: onCancel)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)

            Spacer()

            Text(selectedCount < 2 ? "已选 \(selectedCount) 组 · 轻点继续选" : "已选 \(selectedCount) 组")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)

            Button(action: onMerge) {
                Label("合并为 1 组", systemImage: "arrow.triangle.merge")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(selectedCount >= 2 ? Color.blue : Color.blue.opacity(0.38), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(selectedCount < 2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.6)
        )
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }
}

enum StudioHaptics {
    @MainActor
    static func longPressSelected() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    @MainActor
    static func tapToggled() {
        UISelectionFeedbackGenerator().selectionChanged()
    }
}
