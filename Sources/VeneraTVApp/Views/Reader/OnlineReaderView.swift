import SwiftUI
import VeneraCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Full-screen pure-online tvOS comic reader supporting single-page, double-page spread,
/// continuous vertical Webtoon mode, natural/traditional scroll directions, Siri Remote
/// circular jog-wheel timeline scrubbing, and a Play/Pause HUD overlay.
struct OnlineReaderView: View {
    @Bindable var viewModel: ReaderViewModel
    let appViewModel: AppViewModel
    let initialChapterNumber: Int
    let initialPageNumber: Int
    let initialGroupNumber: Int?
    let onClose: () -> Void

    @State private var isChapterPickerPresented = false
    @State private var isChapterCommentsPresented = false
    @State private var isJogOverlayVisible = false
    @State private var jogHideTask: Task<Void, Never>?

    private typealias ReaderHUDFocusID = TVRowFocusItem<ReaderHUDFocusRow>
    @FocusState private var focusedOverlayItem: ReaderHUDFocusID?

    private enum ReaderHUDFocusRow: Hashable {
        case topHUD
        case jumpRow
        case readingModeRow
        case scrollDirectionRow
        case webtoonWidthRow
    }

    private var isControlsLocked: Bool {
        viewModel.isOverlayVisible || isChapterPickerPresented || isChapterCommentsPresented
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            readerContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()

            if isJogOverlayVisible && !isControlsLocked && !viewModel.pages.isEmpty {
                jogTimelineScrubber
                    .transition(.opacity)
            }

            if viewModel.isOverlayVisible && !isChapterPickerPresented && !isChapterCommentsPresented {
                hudOverlay
                    .transition(.opacity)
            }

            if isChapterPickerPresented {
                ReaderChapterPickerOverlay(
                    viewModel: viewModel,
                    onClose: {
                        isChapterPickerPresented = false
                    },
                    onSelectChapter: { flatIndex in
                        isChapterPickerPresented = false
                        viewModel.isOverlayVisible = false
                        Task {
                            await viewModel.flushProgress()
                            await viewModel.loadChapter(at: flatIndex, initialPageIndex: 0)
                        }
                    }
                )
                .transition(.opacity)
            }

            if isChapterCommentsPresented,
               let details = viewModel.details,
               let chapter = viewModel.currentChapterContext {
                ReaderCommentsOverlay(
                    appViewModel: appViewModel,
                    comic: details,
                    episodeId: chapter.chapterId,
                    onClose: {
                        isChapterCommentsPresented = false
                    }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: viewModel.isOverlayVisible)
        .animation(.easeInOut(duration: 0.18), value: isChapterPickerPresented)
        .animation(.easeInOut(duration: 0.18), value: isChapterCommentsPresented)
        .animation(.easeInOut(duration: 0.15), value: isJogOverlayVisible)
        .onPlayPauseCommand {
            guard !isChapterPickerPresented && !isChapterCommentsPresented else { return }
            viewModel.toggleOverlay()
        }
        .onChange(of: viewModel.isOverlayVisible) { _, visible in
            if visible {
                isJogOverlayVisible = false
                DispatchQueue.main.async {
                    focusedOverlayItem = ReaderHUDFocusID(row: .jumpRow, index: 1, id: "chapter-picker")
                }
            }
        }
        .onExitCommand {
            if isChapterPickerPresented {
                isChapterPickerPresented = false
            } else if isChapterCommentsPresented {
                isChapterCommentsPresented = false
            } else if viewModel.isOverlayVisible {
                viewModel.isOverlayVisible = false
            } else {
                onClose()
            }
        }
        .task {
            await viewModel.start(
                initialChapterNumber: initialChapterNumber,
                initialPageNumber: initialPageNumber,
                initialGroupNumber: initialGroupNumber
            )
        }
        .onDisappear {
            jogHideTask?.cancel()
            let vm = viewModel
            Task { @MainActor in
                await vm.cleanupOnDisappear()
            }
        }
    }

    // MARK: - Main Canvas

    @ViewBuilder
    private var readerContent: some View {
        if viewModel.isLoadingChapter {
            VStack(spacing: 18) {
                ProgressView()
                    .scaleEffect(1.2)
                Text("正在加载章节图片…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } else if let error = viewModel.errorMessage, viewModel.pages.isEmpty {
            TVErrorRetryView(
                message: error,
                retryTitle: "重新加载章节",
                onRetry: {
                    Task {
                        await viewModel.loadChapter(
                            at: viewModel.currentChapterFlatIndex,
                            initialPageIndex: viewModel.currentPageIndex
                        )
                    }
                },
                secondaryTitle: "退出阅读",
                onSecondary: onClose
            )
        } else if viewModel.pages.isEmpty {
            TVEmptyStateView(
                systemImage: "photo",
                title: "章节暂无图片",
                message: "当前章节未返回图片列表。",
                actionTitle: "返回",
                action: onClose
            )
        } else if viewModel.readingMode == .webtoon {
            webtoonReaderCanvas
        } else {
            pagedReaderCanvas
        }
    }

    private var pagedReaderCanvas: some View {
        let indices = viewModel.displayedPageIndices
        return ZStack {
            if indices.count == 2 {
                let leftIndex = viewModel.readingMode.isRightToLeft ? indices[1] : indices[0]
                let rightIndex = viewModel.readingMode.isRightToLeft ? indices[0] : indices[1]
                HStack(spacing: 0) {
                    ReaderPageImageView(
                        viewModel: viewModel,
                        pageIndex: leftIndex,
                        maxPixelSize: 3840,
                        alignment: .trailing
                    )
                    ReaderPageImageView(
                        viewModel: viewModel,
                        pageIndex: rightIndex,
                        maxPixelSize: 3840,
                        alignment: .leading
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
            } else if let singleIndex = indices.first {
                ReaderPageImageView(
                    viewModel: viewModel,
                    pageIndex: singleIndex,
                    maxPixelSize: 3840,
                    alignment: .center
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
            }

            #if canImport(UIKit)
            PagedReaderControlOverlay(
                readingMode: viewModel.readingMode,
                scrollDirection: viewModel.scrollDirection,
                isJogWheelEnabled: viewModel.isJogWheelEnabled,
                isControlsLocked: isControlsLocked,
                onPreviousPage: {
                    Task { await viewModel.goToPreviousPage() }
                },
                onNextPage: {
                    Task { await viewModel.goToNextPage() }
                },
                onToggleOverlay: {
                    viewModel.toggleOverlay()
                },
                onJogStep: { delta in
                    handleJogStep(delta)
                },
                onJogEnded: {
                    scheduleJogOverlayHide()
                }
            )
            .ignoresSafeArea()
            #endif

            if !isControlsLocked {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(pageIndicatorLabel(for: indices))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white.opacity(0.88))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.65), in: Capsule())
                            .padding(28)
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }

    private func pageIndicatorLabel(for indices: [Int]) -> String {
        if indices.count == 2 {
            return "\(indices[0] + 1)-\(indices[1] + 1) / \(viewModel.totalPages)"
        }
        return "\(viewModel.currentDisplayPageNumber) / \(viewModel.totalPages)"
    }

    @ViewBuilder
    private var webtoonReaderCanvas: some View {
        #if canImport(UIKit)
        ZStack {
            WebtoonScrollContainerView(
                chapterId: viewModel.currentChapterContext?.chapterId ?? "ch-\(viewModel.currentChapterFlatIndex)",
                pageCount: viewModel.pages.count,
                pageStates: viewModel.pageStates,
                pageAspectRatios: viewModel.pageAspectRatios,
                widthRatio: viewModel.webtoonWidthRatio,
                scrollDirection: viewModel.scrollDirection,
                isJogWheelEnabled: viewModel.isJogWheelEnabled,
                isControlsLocked: isControlsLocked,
                jumpRequest: viewModel.webtoonJumpRequest,
                imageProvider: { pageIndex in
                    await loadWebtoonUIImage(at: pageIndex)
                },
                onVisiblePageChanged: { pageIndex in
                    viewModel.updateVisibleWebtoonPage(pageIndex)
                },
                onPageAspectRatio: { pageIndex, ratio in
                    viewModel.updatePageAspectRatio(ratio, forPageAt: pageIndex)
                },
                onToggleOverlay: {
                    viewModel.toggleOverlay()
                },
                onJogStep: { delta in
                    handleJogStep(delta)
                },
                onJogEnded: {
                    scheduleJogOverlayHide()
                },
                onNextChapter: {
                    Task { await viewModel.nextChapter() }
                },
                onPreviousChapter: {
                    Task { await viewModel.previousChapter(jumpToLastPage: true) }
                }
            )
            .ignoresSafeArea()

            if !isControlsLocked {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text("\(viewModel.currentDisplayPageNumber) / \(viewModel.totalPages)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white.opacity(0.88))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.65), in: Capsule())
                            .padding(28)
                    }
                }
                .allowsHitTesting(false)
            }
        }
        #else
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(viewModel.pages) { page in
                    ReaderPageImageView(
                        viewModel: viewModel,
                        pageIndex: page.index,
                        maxPixelSize: 3840,
                        alignment: .center
                    )
                    .onAppear {
                        viewModel.preloadWindow(around: page.index)
                    }
                }
            }
        }
        #endif
    }

    #if canImport(UIKit) && canImport(CoreGraphics) && canImport(ImageIO)
    @MainActor
    private func loadWebtoonUIImage(at pageIndex: Int) async -> (image: UIImage, aspectRatio: Double)? {
        guard case .loaded = viewModel.pageState(at: pageIndex) else {
            return nil
        }
        guard let cgImage = await viewModel.downsampledPageImage(at: pageIndex, maxPixelSize: 3840) else {
            return nil
        }
        let height = max(1, cgImage.height)
        let aspectRatio = Double(cgImage.width) / Double(height)
        return (UIImage(cgImage: cgImage), aspectRatio)
    }
    #endif

    // MARK: - Jog Wheel Timeline Scrubber

    private var jogTimelineScrubber: some View {
        let total = max(1, viewModel.totalPages)
        let current = max(1, viewModel.currentDisplayPageNumber)
        let progress = Double(current) / Double(total)

        return VStack {
            Spacer()
            VStack(spacing: 12) {
                HStack {
                    Label("时间线微调跳转", systemImage: "dial.medium.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Text("第 \(current) / \(total) 页")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.white)
                }

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.22))
                        Capsule()
                            .fill(Color.teal)
                            .frame(width: max(12, proxy.size.width * CGFloat(progress)))
                    }
                }
                .frame(height: 10)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
            .frame(maxWidth: 720)
            .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(.white.opacity(0.18), lineWidth: 1)
            )
            .padding(.bottom, 54)
        }
        .allowsHitTesting(false)
    }

    private func handleJogStep(_ delta: Int) {
        guard !viewModel.pages.isEmpty else { return }
        let target = max(0, min(viewModel.pages.count - 1, viewModel.currentPageIndex + delta))
        viewModel.jumpToPage(target)
        isJogOverlayVisible = true
        scheduleJogOverlayHide()
    }

    private func scheduleJogOverlayHide() {
        jogHideTask?.cancel()
        jogHideTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            isJogOverlayVisible = false
        }
    }

    // MARK: - HUD Overlay (Play / Pause)

    private var hudOverlay: some View {
        VStack {
            topHUD
            Spacer()
            bottomHUD
        }
        .padding(44)
        .background(
            LinearGradient(
                colors: [.black.opacity(0.82), .clear, .clear, .black.opacity(0.88)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        )
        .tvRowFocusNavigation(
            focus: $focusedOverlayItem,
            orderedRows: orderedHUDRows,
            preferredItem: preferredHUDItem(for:)
        )
    }

    private var topHUD: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text(viewModel.comicTitle)
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                Text(viewModel.currentChapterContext?.chapterTitle ?? "")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Text("第 \(viewModel.currentDisplayPageNumber) / \(viewModel.totalPages) 页")
                .font(.headline.monospacedDigit())
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(.white.opacity(0.14), in: Capsule())

            Button {
                onClose()
            } label: {
                Label("退出阅读", systemImage: "xmark")
            }
            .buttonStyle(TVPillButtonStyle())
            .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .topHUD, index: 0, id: "close"))
        }
        .tvFullWidthFocusSection()
    }

    private var bottomHUD: some View {
        let hudLabelWidth: CGFloat = 112
        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Text("跳转进度：")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: hudLabelWidth, alignment: .leading)

                Button {
                    Task { await viewModel.previousChapter() }
                } label: {
                    Label("上一话", systemImage: "backward.end.fill")
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .jumpRow, index: 0, id: "prev-ch"))
                .disabled(!viewModel.hasPreviousChapter)

                Button {
                    isChapterPickerPresented = true
                } label: {
                    Label("章节目录", systemImage: "list.bullet")
                }
                .buttonStyle(TVPillButtonStyle(isSelected: true))
                .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .jumpRow, index: 1, id: "chapter-picker"))

                Button {
                    Task { await viewModel.nextChapter() }
                } label: {
                    Label("下一话", systemImage: "forward.end.fill")
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .jumpRow, index: 2, id: "next-ch"))
                .disabled(!viewModel.hasNextChapter)

                if canOpenChapterComments {
                    Button {
                        isChapterCommentsPresented = true
                    } label: {
                        Label("章评", systemImage: "bubble.right")
                    }
                    .buttonStyle(TVPillButtonStyle())
                    .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .jumpRow, index: 3, id: "ch-comments"))
                }

                Spacer()
            }
            .tvFullWidthFocusSection()

            HStack(spacing: 16) {
                Text("阅读模式：")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: hudLabelWidth, alignment: .leading)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(Array(ReadingMode.allCases.enumerated()), id: \.element) { idx, mode in
                            Button(mode.displayName) {
                                viewModel.setReadingMode(mode)
                            }
                            .buttonStyle(TVPillButtonStyle(
                                isSelected: viewModel.readingMode == mode,
                                tint: .teal
                            ))
                            .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .readingModeRow, index: idx, id: mode.rawValue))
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .tvFullWidthFocusSection()

            HStack(spacing: 16) {
                Text("滚动方向：")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: hudLabelWidth, alignment: .leading)

                ForEach(Array(ScrollDirectionMode.allCases.enumerated()), id: \.element) { idx, direction in
                    Button(direction.displayName) {
                        viewModel.setScrollDirection(direction)
                    }
                    .buttonStyle(TVPillButtonStyle(
                        isSelected: viewModel.scrollDirection == direction,
                        tint: .indigo
                    ))
                    .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .scrollDirectionRow, index: idx, id: direction.rawValue))
                }

                Button {
                    viewModel.setJogWheelEnabled(!viewModel.isJogWheelEnabled)
                } label: {
                    Label(
                        viewModel.isJogWheelEnabled ? "圆环时间线：开启" : "圆环时间线：关闭",
                        systemImage: "dial.medium"
                    )
                }
                .buttonStyle(TVPillButtonStyle(isSelected: viewModel.isJogWheelEnabled, tint: .mint))
                .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .scrollDirectionRow, index: ScrollDirectionMode.allCases.count, id: "jog-toggle"))

                Spacer()
            }
            .tvFullWidthFocusSection()

            if viewModel.readingMode == .webtoon {
                HStack(spacing: 16) {
                    Text("条漫宽度：")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: hudLabelWidth, alignment: .leading)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            Text("\(Int((viewModel.webtoonWidthRatio * 100).rounded()))%")
                                .font(.callout.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 56, alignment: .leading)

                            Button("-5%") {
                                viewModel.setWebtoonWidthRatio(viewModel.webtoonWidthRatio - 0.05)
                            }
                            .buttonStyle(TVPillButtonStyle(tint: .orange))
                            .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .webtoonWidthRow, index: 0, id: "minus"))
                            .disabled(viewModel.webtoonWidthRatio <= 0.301)

                            ForEach(Array(WebtoonWidthPreset.allCases.enumerated()), id: \.element) { pIdx, preset in
                                let selected = abs(viewModel.webtoonWidthRatio - preset.rawValue) < 0.025
                                Button(preset.displayName) {
                                    viewModel.setWebtoonWidthRatio(preset.rawValue)
                                }
                                .buttonStyle(TVPillButtonStyle(isSelected: selected, tint: .orange))
                                .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .webtoonWidthRow, index: pIdx + 1, id: "\(preset.rawValue)"))
                            }

                            Button("+5%") {
                                viewModel.setWebtoonWidthRatio(viewModel.webtoonWidthRatio + 0.05)
                            }
                            .buttonStyle(TVPillButtonStyle(tint: .orange))
                            .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .webtoonWidthRow, index: WebtoonWidthPreset.allCases.count + 1, id: "plus"))
                            .disabled(viewModel.webtoonWidthRatio >= 0.999)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .tvFullWidthFocusSection()
            }
        }
        .padding(24)
        .background(.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 1)
        )
    }

    private var orderedHUDRows: [ReaderHUDFocusRow] {
        var rows: [ReaderHUDFocusRow] = [.topHUD, .jumpRow, .readingModeRow, .scrollDirectionRow]
        if viewModel.readingMode == .webtoon {
            rows.append(.webtoonWidthRow)
        }
        return rows
    }

    private func preferredHUDItem(for row: ReaderHUDFocusRow) -> ReaderHUDFocusID? {
        switch row {
        case .topHUD:
            return ReaderHUDFocusID(row: .topHUD, index: 0, id: "close")
        case .jumpRow:
            return ReaderHUDFocusID(row: .jumpRow, index: 1, id: "chapter-picker")
        case .readingModeRow:
            let modes = ReadingMode.allCases
            if let idx = modes.firstIndex(of: viewModel.readingMode) {
                return ReaderHUDFocusID(row: .readingModeRow, index: idx, id: modes[idx].rawValue)
            }
            return ReaderHUDFocusID(row: .readingModeRow, index: 0, id: modes[0].rawValue)
        case .scrollDirectionRow:
            let dirs = ScrollDirectionMode.allCases
            if let idx = dirs.firstIndex(of: viewModel.scrollDirection) {
                return ReaderHUDFocusID(row: .scrollDirectionRow, index: idx, id: dirs[idx].rawValue)
            }
            return ReaderHUDFocusID(row: .scrollDirectionRow, index: 0, id: dirs[0].rawValue)
        case .webtoonWidthRow:
            let presets = WebtoonWidthPreset.allCases
            if let idx = presets.firstIndex(where: { abs(viewModel.webtoonWidthRatio - $0.rawValue) < 0.025 }) {
                return ReaderHUDFocusID(row: .webtoonWidthRow, index: idx + 1, id: "\(presets[idx].rawValue)")
            }
            if viewModel.webtoonWidthRatio > 0.301 {
                return ReaderHUDFocusID(row: .webtoonWidthRow, index: 0, id: "minus")
            }
            return ReaderHUDFocusID(row: .webtoonWidthRow, index: 1, id: "\(presets[0].rawValue)")
        }
    }

    private var canOpenChapterComments: Bool {
        guard let source = appViewModel.allSources.first(where: { $0.key == viewModel.sourceKey }) else {
            return false
        }
        return source.supportsChapterComments && viewModel.details != nil && viewModel.currentChapterContext != nil
    }
}

// MARK: - Single / Spread Page Image Renderer

private struct ReaderPageImageView: View {
    @Bindable var viewModel: ReaderViewModel
    let pageIndex: Int
    var maxPixelSize: Int = 3840
    var alignment: Alignment = .center

    #if canImport(CoreGraphics)
    @State private var cgImage: CGImage?
    #endif

    private var loadState: ReaderPageLoadState {
        viewModel.pageState(at: pageIndex)
    }

    private var stateRenderKey: String {
        switch loadState {
        case .idle:
            return "\(pageIndex):idle"
        case .loading:
            return "\(pageIndex):loading"
        case .loaded(let data):
            return "\(pageIndex):loaded:\(data.count)"
        case .failed(let message):
            return "\(pageIndex):failed:\(message)"
        }
    }

    var body: some View {
        ZStack(alignment: alignment) {
            #if canImport(CoreGraphics)
            if let cgImage {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            } else {
                statusPlaceholder
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            #else
            statusPlaceholder
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            #endif
        }
        .task(id: stateRenderKey) {
            await refreshDecodedImage()
        }
    }

    @ViewBuilder
    private var statusPlaceholder: some View {
        switch loadState {
        case .failed(let message):
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title)
                    .foregroundStyle(.orange)
                Text("第 \(pageIndex + 1) 页加载失败：\(message)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("重试该页") {
                    viewModel.retryPage(at: pageIndex)
                }
                .buttonStyle(TVPillButtonStyle(isSelected: true))
            }
            .padding(40)
        case .idle, .loading, .loaded:
            VStack(spacing: 12) {
                ProgressView()
                Text("正在加载第 \(pageIndex + 1) 页…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(40)
        }
    }

    @MainActor
    private func refreshDecodedImage() async {
        #if canImport(CoreGraphics) && canImport(ImageIO)
        guard case .loaded = loadState else {
            cgImage = nil
            return
        }
        let decoded = await viewModel.downsampledPageImage(at: pageIndex, maxPixelSize: maxPixelSize)
        guard !Task.isCancelled else { return }
        cgImage = decoded
        if let decoded {
            let ratio = Double(decoded.width) / Double(max(1, decoded.height))
            viewModel.updatePageAspectRatio(ratio, forPageAt: pageIndex)
        }
        #endif
    }
}

// MARK: - Full-Screen Opaque Chapter Picker Overlay

private struct ReaderChapterPickerOverlay: View {
    @Bindable var viewModel: ReaderViewModel
    let onClose: () -> Void
    let onSelectChapter: (Int) -> Void

    @FocusState private var isCloseButtonFocused: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.96).ignoresSafeArea()

            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 20) {
                    Text("选择章节（共 \(viewModel.totalChaptersCount) 话）")
                        .font(.title2.weight(.bold))

                    Spacer()

                    Button("关闭") {
                        onClose()
                    }
                    .buttonStyle(TVPillButtonStyle())
                    .focused($isCloseButtonFocused)
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .padding(.top, 44)
                .focusSection()

                ScrollView {
                    LazyVGrid(columns: TVLayout.chapterGridColumns, spacing: 20) {
                        ForEach(Array(viewModel.allFlatChapters.enumerated()), id: \.offset) { idx, chapter in
                            let isCurrent = idx == viewModel.currentChapterFlatIndex
                            Button {
                                onSelectChapter(idx)
                            } label: {
                                HStack {
                                    Text(chapter.title)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(2)
                                    Spacer()
                                    if isCurrent {
                                        Image(systemName: "play.fill")
                                            .font(.caption)
                                    }
                                }
                                .padding(.horizontal, 20)
                                .padding(.vertical, 16)
                            }
                            .buttonStyle(TVSurfaceCardButtonStyle(isSelected: isCurrent))
                        }
                    }
                    .padding(.horizontal, TVLayout.horizontalPadding)
                    .padding(.bottom, 60)
                }
            }
        }
        .onAppear {
            DispatchQueue.main.async {
                isCloseButtonFocused = true
            }
        }
    }
}

// MARK: - Full-Screen Opaque Chapter Comments Overlay

private struct ReaderCommentsOverlay: View {
    let appViewModel: AppViewModel
    let comic: ComicDetails
    let episodeId: String
    let onClose: () -> Void

    @FocusState private var isCloseFocused: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.96).ignoresSafeArea()

            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("章节评论")
                        .font(.title2.weight(.bold))
                    Spacer()
                    Button("关闭") {
                        onClose()
                    }
                    .buttonStyle(TVPillButtonStyle())
                    .focused($isCloseFocused)
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .padding(.top, 44)

                CommentsView(
                    appViewModel: appViewModel,
                    comic: comic,
                    episodeId: episodeId
                )
            }
        }
        .onAppear {
            DispatchQueue.main.async {
                isCloseFocused = true
            }
        }
    }
}
