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
            didFail = true
            isLoading = false
            return
        }

        // A changed taskIdentity cancels the previous task but reuses this view's state.
        // Drop the old bitmap so a new URL/size never shows the previous image while loading.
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
            isLoading = false
        } catch {
            guard !Task.isCancelled else {
                isLoading = false
                return
            }
            cgImage = nil
            didFail = true
            isLoading = false
        }
        #else
        isLoading = false
        didFail = true
        #endif
    }
}
