import SwiftUI
import VeneraCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Full-screen pure-online tvOS comic reader supporting LTR, RTL, and Vertical Webtoon modes,
/// sliding-window preloading, Siri Remote navigation, and Play/Pause HUD overlay.
/// Strictly omits any offline download UI.
struct OnlineReaderView: View {
    @Bindable var viewModel: ReaderViewModel
    let appViewModel: AppViewModel
    let initialChapterNumber: Int
    let initialPageNumber: Int
    let initialGroupNumber: Int?
    let onClose: () -> Void

    @FocusState private var isPagedCanvasFocused: Bool
    @FocusState private var focusedWebtoonPageIndex: Int?
    @State private var isChapterPickerPresented = false
    @State private var isChapterCommentsPresented = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            readerContent

            if viewModel.isOverlayVisible {
                hudOverlay
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: viewModel.isOverlayVisible)
        .onPlayPauseCommand {
            viewModel.toggleOverlay()
        }
        .onChange(of: viewModel.isOverlayVisible) { _, visible in
            if !visible {
                if viewModel.readingMode.isPaged {
                    isPagedCanvasFocused = true
                } else {
                    focusedWebtoonPageIndex = viewModel.currentPageIndex
                }
            }
        }
        .onExitCommand {
            if viewModel.isOverlayVisible {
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
            if viewModel.readingMode.isPaged {
                isPagedCanvasFocused = true
            } else {
                focusedWebtoonPageIndex = viewModel.currentPageIndex
            }
        }
        .onDisappear {
            let vm = viewModel
            Task { @MainActor in
                await vm.cleanupOnDisappear()
            }
        }
        .sheet(isPresented: $isChapterPickerPresented) {
            ReaderChapterPickerSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $isChapterCommentsPresented) {
            if let details = viewModel.details, let chapter = viewModel.currentChapterContext {
                CommentsView(
                    appViewModel: appViewModel,
                    comic: details,
                    episodeId: chapter.chapterId
                )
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
        ZStack {
            ReaderPageImageView(
                viewModel: viewModel,
                pageIndex: viewModel.currentPageIndex,
                maxPixelSize: 3840
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Focusable Siri Remote primary-action responder when HUD is hidden.
            if !viewModel.isOverlayVisible {
                Button {
                    Task { await viewModel.goToNextPage() }
                } label: {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($isPagedCanvasFocused)
                .onAppear {
                    isPagedCanvasFocused = true
                }
                .onMoveCommand { direction in
                    handlePagedMove(direction)
                }
            }

            if !viewModel.isOverlayVisible {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text("\(viewModel.currentDisplayPageNumber) / \(viewModel.totalPages)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white.opacity(0.88))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.6), in: Capsule())
                            .padding(28)
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }

    private var webtoonReaderCanvas: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 12) {
                    ForEach(viewModel.pages) { page in
                        ReaderPageImageView(
                            viewModel: viewModel,
                            pageIndex: page.index,
                            maxPixelSize: 3840,
                            fixedAspectWidthFit: true
                        )
                        .id(page.index)
                        .focusable(!viewModel.isOverlayVisible)
                        .focused($focusedWebtoonPageIndex, equals: page.index)
                        .onAppear {
                            viewModel.preloadWindow(around: page.index)
                        }
                    }

                    if viewModel.hasNextChapter {
                        Button {
                            Task {
                                await viewModel.nextChapter()
                                focusedWebtoonPageIndex = 0
                            }
                        } label: {
                            Label("下一话", systemImage: "forward.end.fill")
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: true))
                        .padding(.vertical, 36)
                    }
                }
                .padding(.horizontal, 120)
                .padding(.vertical, 24)
            }
            .onAppear {
                proxy.scrollTo(viewModel.currentPageIndex, anchor: .top)
            }
            .onChange(of: focusedWebtoonPageIndex) { _, newIndex in
                if let newIndex {
                    viewModel.goToPage(newIndex)
                }
            }
            .onChange(of: viewModel.currentPageIndex) { _, newIndex in
                if viewModel.readingMode == .webtoon {
                    withAnimation {
                        proxy.scrollTo(newIndex, anchor: .top)
                    }
                }
            }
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
                colors: [.black.opacity(0.8), .clear, .clear, .black.opacity(0.85)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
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
        }
        .focusSection()
    }

    private var bottomHUD: some View {
        VStack(spacing: 20) {
            HStack(spacing: 18) {
                Button {
                    Task { await viewModel.previousChapter() }
                } label: {
                    Label("上一话", systemImage: "backward.end.fill")
                }
                .buttonStyle(TVPillButtonStyle())
                .disabled(!viewModel.hasPreviousChapter)

                Button {
                    Task { await viewModel.goToPreviousPage() }
                } label: {
                    Label("上一页", systemImage: "chevron.left")
                }
                .buttonStyle(TVPillButtonStyle())

                Button {
                    isChapterPickerPresented = true
                } label: {
                    Label("章节目录", systemImage: "list.bullet")
                }
                .buttonStyle(TVPillButtonStyle(isSelected: true))

                Button {
                    Task { await viewModel.goToNextPage() }
                } label: {
                    Label("下一页", systemImage: "chevron.right")
                }
                .buttonStyle(TVPillButtonStyle())

                Button {
                    Task { await viewModel.nextChapter() }
                } label: {
                    Label("下一话", systemImage: "forward.end.fill")
                }
                .buttonStyle(TVPillButtonStyle())
                .disabled(!viewModel.hasNextChapter)

                if canOpenChapterComments {
                    Button {
                        isChapterCommentsPresented = true
                    } label: {
                        Label("章评", systemImage: "bubble.right")
                    }
                    .buttonStyle(TVPillButtonStyle())
                }
            }

            HStack(spacing: 16) {
                Text("阅读模式：")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                ForEach(ReadingMode.allCases, id: \.self) { mode in
                    Button(mode.displayName) {
                        viewModel.setReadingMode(mode)
                    }
                    .buttonStyle(TVPillButtonStyle(
                        isSelected: viewModel.readingMode == mode,
                        tint: .teal
                    ))
                }

                Spacer()

                Button("继续阅读") {
                    viewModel.isOverlayVisible = false
                    if viewModel.readingMode.isPaged {
                        isPagedCanvasFocused = true
                    } else {
                        focusedWebtoonPageIndex = viewModel.currentPageIndex
                    }
                }
                .buttonStyle(TVPillButtonStyle(isSelected: true))
            }
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .focusSection()
    }

    private var canOpenChapterComments: Bool {
        guard let source = appViewModel.allSources.first(where: { $0.key == viewModel.sourceKey }) else {
            return false
        }
        return source.supportsChapterComments && viewModel.details != nil && viewModel.currentChapterContext != nil
    }

    private func handlePagedMove(_ direction: MoveCommandDirection) {
        switch direction {
        case .left:
            Task {
                if viewModel.readingMode.isRightToLeft {
                    await viewModel.goToNextPage()
                } else {
                    await viewModel.goToPreviousPage()
                }
            }
        case .right:
            Task {
                if viewModel.readingMode.isRightToLeft {
                    await viewModel.goToPreviousPage()
                } else {
                    await viewModel.goToNextPage()
                }
            }
        case .up:
            viewModel.isOverlayVisible = true
        case .down:
            viewModel.isOverlayVisible = true
        @unknown default:
            break
        }
    }
}

// MARK: - Single Page Image Renderer

private struct ReaderPageImageView: View {
    @Bindable var viewModel: ReaderViewModel
    let pageIndex: Int
    var maxPixelSize: Int = 3840
    var fixedAspectWidthFit: Bool = false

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
        ZStack {
            #if canImport(CoreGraphics)
            if let cgImage {
                if fixedAspectWidthFit {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity)
                } else {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                statusPlaceholder
            }
            #else
            statusPlaceholder
            #endif
        }
        .frame(minHeight: fixedAspectWidthFit ? 540 : nil)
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
        #endif
    }
}

// MARK: - Chapter Picker Sheet

private struct ReaderChapterPickerSheet: View {
    @Bindable var viewModel: ReaderViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: TVLayout.chapterGridColumns, spacing: 20) {
                    ForEach(Array(viewModel.allFlatChapters.enumerated()), id: \.offset) { idx, chapter in
                        let isCurrent = idx == viewModel.currentChapterFlatIndex
                        Button {
                            dismiss()
                            Task {
                                await viewModel.flushProgress()
                                await viewModel.loadChapter(at: idx, initialPageIndex: 0)
                            }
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
                .padding(60)
            }
            .navigationTitle("选择章节（共 \(viewModel.totalChaptersCount) 话）")
        }
    }
}
