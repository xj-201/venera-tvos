import SwiftUI
import VeneraCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Floating glassmorphic arc-timeline preview overlay:
/// - Single / Double-page mode: horizontal floating thumbnail strip centered on `timelinePreviewPageIndex`.
/// - Webtoon (`条漫`) mode: floating vertical column (`竖列`) of page thumbnails docked along the trailing edge.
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

    // MARK: - Single / Double-Page Horizontal Floating Preview

    private var pagedHorizontalStripPreview: some View {
        let total = max(1, viewModel.totalPages)
        let previewIdx = max(0, min(total - 1, viewModel.timelinePreviewPageIndex))
        let displayNum = viewModel.previewDisplayPageNumber
        let progress = Double(displayNum) / Double(total)
        let baseOffsets = viewModel.readingMode.isRightToLeft ? [2, 1, 0, -1, -2] : [-2, -1, 0, 1, 2]
        let visibleIndices = baseOffsets
            .map { previewIdx + $0 }
            .filter { $0 >= 0 && $0 < total }

        return VStack {
            Spacer()

            VStack(spacing: 18) {
                HStack(spacing: 16) {
                    Label("时间线预览", systemImage: "photo.on.rectangle.angled")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)

                    Text("确定键跳转 · 返回键取消")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))

                    Spacer()

                    Text("第 \(displayNum) / \(total) 页")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.white)
                }

                HStack(spacing: 18) {
                    ForEach(visibleIndices, id: \.self) { idx in
                        let distance = abs(idx - previewIdx)
                        let isSelected = distance == 0
                        let cardWidth: CGFloat = isSelected ? 210 : (distance == 1 ? 156 : 124)
                        let cardHeight: CGFloat = isSelected ? 290 : (distance == 1 ? 216 : 172)

                        VStack(spacing: 8) {
                            ZStack(alignment: .bottomTrailing) {
                                ReaderPreviewThumbnailView(
                                    viewModel: viewModel,
                                    pageIndex: idx,
                                    maxPixelSize: isSelected ? 560 : 320
                                )
                                .frame(width: cardWidth, height: cardHeight)
                                .background(Color.black.opacity(0.55))
                                .clipShape(RoundedRectangle(cornerRadius: isSelected ? 16 : 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: isSelected ? 16 : 12, style: .continuous)
                                        .strokeBorder(
                                            isSelected ? Color.teal : Color.white.opacity(0.2),
                                            lineWidth: isSelected ? 3.5 : 1
                                        )
                                )
                                .shadow(
                                    color: isSelected ? Color.teal.opacity(0.42) : .black.opacity(0.45),
                                    radius: isSelected ? 18 : 8,
                                    y: isSelected ? 6 : 3
                                )

                                if idx == viewModel.currentPageIndex {
                                    Text("当前")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(.black.opacity(0.75), in: Capsule())
                                        .padding(8)
                                }
                            }

                            Text("第 \(idx + 1) 页")
                                .font(isSelected ? .callout.monospacedDigit().weight(.bold) : .caption.monospacedDigit())
                                .foregroundStyle(isSelected ? .white : .white.opacity(0.72))
                        }
                        .opacity(isSelected ? 1.0 : (distance == 1 ? 0.78 : 0.5))
                    }
                }
                .animation(.easeOut(duration: 0.14), value: previewIdx)

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.2))
                        Capsule()
                            .fill(Color.teal)
                            .frame(width: max(14, proxy.size.width * CGFloat(progress)))
                    }
                }
                .frame(height: 8)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .frame(maxWidth: 1020)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(.white.opacity(0.2), lineWidth: 1)
            )
            .padding(.bottom, 48)
        }
    }

    // MARK: - Webtoon Vertical Column (`竖列`) Floating Preview

    private var webtoonVerticalColumnPreview: some View {
        let total = max(1, viewModel.totalPages)
        let previewIdx = max(0, min(total - 1, viewModel.timelinePreviewPageIndex))
        let displayNum = viewModel.previewDisplayPageNumber

        return HStack {
            Spacer()

            VStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Label("预览跳转", systemImage: "rectangle.stack")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                        Spacer()
                        Text("\(displayNum) / \(total)")
                            .font(.callout.monospacedDigit().weight(.bold))
                            .foregroundStyle(.teal)
                    }
                    Text("上下选择 · 确定跳转 · 返回取消")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.7))
                }
                .padding(.horizontal, 6)

                ScrollViewReader { scrollProxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 14) {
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
                        .padding(.vertical, 12)
                        .padding(.horizontal, 6)
                    }
                    .onAppear {
                        scrollProxy.scrollTo(previewIdx, anchor: .center)
                    }
                    .onChange(of: previewIdx) { _, newValue in
                        withAnimation(.easeOut(duration: 0.14)) {
                            scrollProxy.scrollTo(newValue, anchor: .center)
                        }
                    }
                }
            }
            .padding(18)
            .frame(width: 344)
            .frame(maxHeight: 920)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .background(Color.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(.white.opacity(0.2), lineWidth: 1)
            )
            .padding(.trailing, 54)
            .padding(.vertical, 54)
        }
    }

    private func webtoonPreviewItem(
        pageIndex: Int,
        isSelected: Bool,
        isCurrentPage: Bool
    ) -> some View {
        let cardWidth: CGFloat = 286
        let rawAspect = viewModel.pageAspectRatios[pageIndex] ?? 0.72
        let safeAspect = (rawAspect.isFinite && rawAspect > 0) ? rawAspect : 0.72
        let cardHeight = min(360, max(140, round(cardWidth / CGFloat(safeAspect))))

        return ZStack(alignment: .bottomLeading) {
            ReaderPreviewThumbnailView(
                viewModel: viewModel,
                pageIndex: pageIndex,
                maxPixelSize: 420
            )
            .frame(width: cardWidth, height: cardHeight)
            .background(Color.black.opacity(0.55))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.teal : Color.white.opacity(0.18),
                        lineWidth: isSelected ? 3.5 : 1
                    )
            )
            .shadow(
                color: isSelected ? Color.teal.opacity(0.45) : .clear,
                radius: 14,
                y: 4
            )
            .scaleEffect(isSelected ? 1.03 : 0.96)
            .opacity(isSelected ? 1.0 : 0.74)

            HStack(spacing: 6) {
                Text("第 \(pageIndex + 1) 页")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        isSelected ? Color.teal.opacity(0.9) : Color.black.opacity(0.75),
                        in: Capsule()
                    )

                if isCurrentPage {
                    Text("当前")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.22), in: Capsule())
                }
            }
            .padding(10)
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
