import SwiftUI
import VeneraCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Loads and displays a downsampled online cover or thumbnail via `ImageCacheService`.
struct AsyncCachedImage: View {
    let url: String
    let sourceKey: String?
    let comicId: String?
    let imageCache: ImageCacheService
    var maxPixelSize: Int = 720
    var contentMode: ContentMode = .fill

    #if canImport(CoreGraphics)
    @State private var cgImage: CGImage?
    #endif
    @State private var isLoading = false
    @State private var didFail = false
    /// 当前 `cgImage` 对应的 URL。
    ///
    /// 用途：详情页的封面在「加载中」与「加载完成」两个阶段，`displayCover` 会从
    /// `initialComic.cover` 切到 `details.cover`——**字符串通常相同**，但 SwiftUI
    /// 仍会重新求值 `taskIdentity` 并重跑 `loadImage()`。原实现无条件把 `cgImage`
    /// 置 nil，导致封面短暂消失再重新出现（用户可见的闪烁）。
    ///
    /// 记住已加载的 URL 后，同 URL 可直接复用位图；真正换图时（不同 URL）仍然清空，
    /// 不会出现「串上一张图」的问题。
    @State private var loadedURL: String?

    private var taskIdentity: String {
        "\(sourceKey ?? "")|\(comicId ?? "")|\(url)|\(maxPixelSize)"
    }

    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .overlay {
                #if canImport(CoreGraphics)
                if let cgImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                } else if didFail {
                    fallbackView
                } else if isLoading {
                    ProgressView()
                        .scaleEffect(0.85)
                } else {
                    fallbackView
                }
                #else
                fallbackView
                #endif
            }
            .clipped()
            .task(id: taskIdentity) {
                await loadImage()
            }
    }

    private var fallbackView: some View {
        Image(systemName: didFail ? "photo.badge.exclamationmark" : "photo")
            .font(.title2)
            .foregroundStyle(.secondary)
    }

    @MainActor
    private func loadImage() async {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            #if canImport(CoreGraphics)
            cgImage = nil
            #endif
            loadedURL = nil
            didFail = true
            isLoading = false
            return
        }

        // 同一个 URL 且已有位图：直接复用，避免「先清空再重新加载」造成的闪烁。
        //
        // 详情页封面在两个阶段会取到同一个 URL（initialComic.cover -> details.cover），
        // 但 taskIdentity 变化会重跑本函数。原实现在这里无条件 cgImage = nil，
        // 于是用户看到封面消失一会儿再回来。
        #if canImport(CoreGraphics)
        if loadedURL == trimmed, cgImage != nil {
            isLoading = false
            didFail = false
            return
        }
        #endif

        // URL 真的变了：丢弃旧位图，避免新位置短暂显示上一张图（串图比闪烁更严重）。
        #if canImport(CoreGraphics)
        cgImage = nil
        #endif
        isLoading = true
        didFail = false

        #if canImport(CoreGraphics) && canImport(ImageIO)
        do {
            let decoded = try await imageCache.loadThumbnailCGImage(
                url: trimmed,
                sourceKey: sourceKey,
                comicId: comicId,
                maxPixelSize: maxPixelSize
            )
            guard !Task.isCancelled else {
                isLoading = false
                return
            }
            cgImage = decoded
            loadedURL = trimmed
            isLoading = false
        } catch {
            guard !Task.isCancelled else {
                isLoading = false
                return
            }
            cgImage = nil
            loadedURL = nil
            didFail = true
            isLoading = false
        }
        #else
        isLoading = false
        didFail = true
        #endif
    }
}
