import SwiftUI
import Photos

/// 通用照片/视频缩略图组件（严格约束方格尺寸 + 视频时长角标）。
struct PhotoThumb: View, Equatable {
    let item: PhotoItem
    let library: PhotoLibraryService
    @State private var image: UIImage?
    @State private var requestID: PHImageRequestID?
    @State private var loadedItemID: String?

    static func == (lhs: PhotoThumb, rhs: PhotoThumb) -> Bool {
        lhs.item.id == rhs.item.id &&
        lhs.item.mediaType == rhs.item.mediaType &&
        lhs.item.duration == rhs.item.duration
    }

    static let thumbSize: CGFloat = 84
    static let thumbPixelSize: CGSize = {
        let side = thumbSize * min(UIScreen.main.scale, 2.5)
        return CGSize(width: side, height: side)
    }()

    var body: some View {
        let displayed = (loadedItemID == item.id ? image : nil)
            ?? library.cachedThumbnail(for: item.id, targetSize: Self.thumbPixelSize)
        Color(.secondarySystemFill)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let displayed {
                    Image(uiImage: displayed)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                if item.mediaType == .video {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 8))
                        Text(Self.formatDuration(item.duration))
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(5)
                }
            }
            .contentShape(Rectangle())
            .onAppear { loadThumbnail() }
            .onChange(of: item.id) { _, _ in
                cancelRequest()
                loadThumbnail()
            }
            .onDisappear { cancelRequest() }
    }

    private func loadThumbnail() {
        let targetID = item.id
        let target = Self.thumbPixelSize
        if let cached = library.cachedThumbnail(for: targetID, targetSize: target) {
            if loadedItemID != targetID || image !== cached {
                image = cached
                loadedItemID = targetID
            }
            return
        }
        if loadedItemID != targetID {
            image = nil
        }
        requestID = library.requestCachedThumbnail(
            for: item.asset,
            targetSize: target,
            contentMode: .aspectFill
        ) { img in
            if targetID == self.item.id {
                self.image = img
                self.loadedItemID = targetID
            }
        }
    }

    private func cancelRequest() {
        if let id = requestID {
            library.cancelImageRequest(id)
            requestID = nil
        }
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}
