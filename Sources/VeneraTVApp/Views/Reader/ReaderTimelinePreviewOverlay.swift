import SwiftUI
import VeneraCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Borderless floating image-only arc-timeline preview overlay:
/// - Single / Double-page mode: tight horizontal strip of floating comic page thumbnails at the bottom.
/// - Webtoon (`条漫`) mode: floating vertical column (`竖列`) of page thumbnails docked on the trailing edge.
struct ReaderTimelinePreviewOverlay: View {
    @Bindable var viewModel: ReaderViewModel

    var body: some View {
        Group {
            if viewModel.readingMode == .webtoon {
                webtoonVerticalColumnPreview
            } else {
                pagedHorizontalStripPreview
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Single / Double-Page Borderless Horizontal Floating Thumbnails

    private var pagedHorizontalStripPreview: some View {
        let total = max(1, viewModel.totalPages)
        let previewIdx = max(0, min(total - 1, viewModel.timelinePreviewPageIndex))
        let baseOffsets = viewModel.readingMode.isRightToLeft
            ? [2, 1, 0, -1, -2]
            : [-2, -1, 0, 1, 2]
        let visibleIndices = baseOffsets
            .map { previewIdx + $0 }
            .filter { $0 >= 0 && $0 < total }

        return VStack {
            Spacer()

            HStack(alignment: .bottom, spacing: 12) {
                ForEach(visibleIndices, id: \.self) { idx in
                    pagedThumbnailCard(
                        pageIndex: idx,
                        distance: abs(idx - previewIdx),
                        isCurrentPage: idx == viewModel.currentPageIndex
                    )
                }
            }
            .animation(.easeOut(duration: 0.14), value: previewIdx)
            .padding(.horizontal, 44)
            .padding(.bottom, 38)
        }
    }

    private func pagedThumbnailCard(
        pageIndex: Int,
        distance: Int,
        isCurrentPage: Bool
    ) -> some View {
        let isSelected = distance == 0
        let baseHeight: CGFloat = isSelected ? 360 : (distance == 1 ? 276 : 226)
        let rawAspect = viewModel.pageAspectRatios[pageIndex] ?? 0.72
        let safeAspect = (rawAspect.isFinite && rawAspect > 0) ? rawAspect : 0.72
        let maxWidth: CGFloat = isSelected ? 480 : 340
        let cardWidth = min(maxWidth, max(144, round(baseHeight * CGFloat(safeAspect))))

        return ZStack(alignment: .bottom) {
            ReaderPreviewThumbnailView(
                viewModel: viewModel,
                pageIndex: pageIndex,
                maxPixelSize: isSelected ? 760 : 460
            )
            .frame(width: cardWidth, height: baseHeight)
            .background(Color.black.opacity(0.68))
            .clipShape(RoundedRectangle(cornerRadius: isSelected ? 12 : 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: isSelected ? 12 : 9, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.white : Color.white.opacity(0.24),
                        lineWidth: isSelected ? 3.5 : 1
                    )
            )
            .shadow(
                color: isSelected ? .black.opacity(0.75) : .black.opacity(0.5),
                radius: isSelected ? 22 : 10,
                y: isSelected ? 8 : 4
            )

            HStack(spacing: 4) {
                Text("\(pageIndex + 1)")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(.white)
                if isCurrentPage {
                    Circle()
                        .fill(Color.teal)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                isSelected ? Color.teal.opacity(0.92) : Color.black.opacity(0.72),
                in: Capsule()
            )
            .padding(.bottom, 7)
        }
        .opacity(isSelected ? 1.0 : (distance == 1 ? 0.88 : (distance == 2 ? 0.74 : 0.58)))
    }

    // MARK: - Webtoon Borderless Vertical Column (`竖列`) Floating Thumbnails

    private var webtoonVerticalColumnPreview: some View {
        let total = max(1, viewModel.totalPages)
        let previewIdx = max(0, min(total - 1, viewModel.timelinePreviewPageIndex))

        return HStack {
            Spacer()

            ScrollViewReader { scrollProxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 12) {
                        ForEach(viewModel.pages) { page in
                            webtoonPreviewItem(
                                pageIndex: page.index,
                                isSelected: page.index == previewIdx,
                                isCurrentPage: page.index == viewModel.currentPageIndex
                            )
                            .id(page.index)
                            .onAppear {
                                viewModel.ensurePreviewPageLoaded(at: page.index)
                            }
                        }
                    }
                    .padding(.vertical, 16)
                    .padding(.horizontal, 10)
                }
                .frame(width: 360)
                .frame(maxHeight: 960)
                .onAppear {
                    scrollProxy.scrollTo(previewIdx, anchor: .center)
                }
                .onChange(of: previewIdx) { _, newValue in
                    withAnimation(.easeOut(duration: 0.14)) {
                        scrollProxy.scrollTo(newValue, anchor: .center)
                    }
                }
            }
            .padding(.trailing, 46)
            .padding(.vertical, 44)
        }
    }

    private func webtoonPreviewItem(
        pageIndex: Int,
        isSelected: Bool,
        isCurrentPage: Bool
    ) -> some View {
        let cardWidth: CGFloat = 320
        let rawAspect = viewModel.pageAspectRatios[pageIndex] ?? 0.72
        let safeAspect = (rawAspect.isFinite && rawAspect > 0) ? rawAspect : 0.72
        let cardHeight = min(460, max(172, round(cardWidth / CGFloat(safeAspect))))

        return ZStack(alignment: .bottomTrailing) {
            ReaderPreviewThumbnailView(
                viewModel: viewModel,
                pageIndex: pageIndex,
                maxPixelSize: 640
            )
            .frame(width: cardWidth, height: cardHeight)
            .background(Color.black.opacity(0.68))
            .clipShape(RoundedRectangle(cornerRadius: isSelected ? 12 : 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: isSelected ? 12 : 9, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.white : Color.white.opacity(0.22),
                        lineWidth: isSelected ? 3.5 : 1
                    )
            )
            .shadow(
                color: isSelected ? .black.opacity(0.75) : .black.opacity(0.45),
                radius: isSelected ? 18 : 8,
                y: 4
            )
            .scaleEffect(isSelected ? 1.04 : 0.96)
            .opacity(isSelected ? 1.0 : 0.78)

            HStack(spacing: 4) {
                Text("\(pageIndex + 1)")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(.white)
                if isCurrentPage {
                    Circle()
                        .fill(Color.teal)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                isSelected ? Color.teal.opacity(0.92) : Color.black.opacity(0.72),
                in: Capsule()
            )
            .padding(8)
        }
        .animation(.easeOut(duration: 0.14), value: isSelected)
    }
}

// MARK: - Lightweight Preview Thumbnail Decoder

private struct ReaderPreviewThumbnailView: View {
    @Bindable var viewModel: ReaderViewModel
    let pageIndex: Int
    var maxPixelSize: Int = 480

    #if canImport(CoreGraphics)
    @State private var cgImage: CGImage?
    #endif

    private var loadState: ReaderPageLoadState {
        viewModel.previewPageState(at: pageIndex)
    }

    private var stateRenderKey: String {
        switch loadState {
        case .idle:
            return "preview:\(pageIndex):idle"
        case .loading:
            return "preview:\(pageIndex):loading"
        case .loaded(let data):
            return "preview:\(pageIndex):loaded:\(data.count)"
        case .failed(let message):
            return "preview:\(pageIndex):failed:\(message)"
        }
    }

    var body: some View {
        ZStack {
            #if canImport(CoreGraphics)
            if let cgImage {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                placeholder
            }
            #else
            placeholder
            #endif
        }
        .task(id: stateRenderKey) {
            await refreshPreviewImage()
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        switch loadState {
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
        case .idle, .loading, .loaded:
            ProgressView()
                .tint(.white.opacity(0.8))
        }
    }

    @MainActor
    private func refreshPreviewImage() async {
        #if canImport(CoreGraphics) && canImport(ImageIO)
        guard case .loaded = loadState else {
            cgImage = nil
            return
        }
        let decoded = await viewModel.downsampledPreviewImage(at: pageIndex, maxPixelSize: maxPixelSize)
        guard !Task.isCancelled else { return }
        cgImage = decoded
        #endif
    }
}
