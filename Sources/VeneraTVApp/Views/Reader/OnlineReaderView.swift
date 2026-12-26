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
    @State private var commentComposerState = CommentComposerState(isAvailable: false, isFocused: false)
    @State private var commentComposerFocusRequest: CommentComposerFocusRequest?
    @State private var isJogOverlayVisible = false
    @State private var jogHideTask: Task<Void, Never>?
    @State private var isZoomed = false
    @State private var zoomPanOffset: CGSize = .zero
    /// ORCH-02（分页模式）：解码失败占位图由子视图 `ReaderPageImageView` 的
    /// `@State decodeFailed` 驱动，此时 VM 的 pageState 仍是 `.loaded`。
    /// 子视图上报后暂存于此，与 VM 的 `.failed` 合并为统一的重试态，
    /// 使 select 单击同样进入「重试该页」而不是「翻到下一页」。不改 VM 状态机。
    @State private var decodeFailedPageIndices: Set<Int> = []

    private let zoomedScale: CGFloat = 2.4

    private typealias ReaderHUDFocusID = TVRowFocusItem<ReaderHUDFocusRow>
    @FocusState private var focusedOverlayItem: ReaderHUDFocusID?

    private enum ReaderHUDFocusRow: Hashable {
        case topHUD
        case jumpRow
        case readingModeRow
        case scrollDirectionRow
        case webtoonWidthRow
    }

    /// WP-12：跳转行每个按钮的**固定语义槽位**。
    ///
    /// TVRowFocusItem 的 Hashable 身份是 (row, index, id) 三元组。旧实现把
    /// jog-toggle / jog-preview-toggle 的 index 写成 canOpenChapterComments ? 4 : 3，
    /// 而 canOpenChapterComments 依赖异步到达的 viewModel.details：details 一到，
    /// 章评按钮出现，这两个按钮的 index 从 3/4 变成 4/5，身份随之改变 —— 此时
    /// .focused(equals:) 里保存的旧身份再也匹配不上任何视图，tvOS 侧表现为
    /// 「HUD 焦点突然消失」。
    ///
    /// 固定槽位后，条件按钮只影响它自己那一格是否存在，不影响其它按钮的身份。
    /// 槽位值只用于身份与行内偏好项匹配（HUD 行不是多列 grid，index 不参与原生排布）。
    private enum ReaderHUDJumpSlot {
        static let previousChapter = 0
        static let chapterPicker = 1
        static let nextChapter = 2
        static let chapterComments = 3
        static let jogToggle = 4
        static let jogPreviewToggle = 5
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

            if viewModel.isTimelinePreviewActive && !isControlsLocked && !viewModel.pages.isEmpty {
                ReaderTimelinePreviewOverlay(viewModel: viewModel)
                    .transition(.opacity)
            } else if isJogOverlayVisible && !isControlsLocked && !viewModel.pages.isEmpty {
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
                    focusComposerRequest: commentComposerFocusRequest,
                    onComposerStateChange: { state in
                        commentComposerState = state
                    },
                    onClose: {
                        isChapterCommentsPresented = false
                        commentComposerState = CommentComposerState(isAvailable: false, isFocused: false)
                    }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: viewModel.isOverlayVisible)
        .animation(.easeInOut(duration: 0.18), value: isChapterPickerPresented)
        .animation(.easeInOut(duration: 0.18), value: isChapterCommentsPresented)
        .animation(.easeInOut(duration: 0.15), value: isJogOverlayVisible)
        .animation(.easeInOut(duration: 0.16), value: viewModel.isTimelinePreviewActive)
        .onPlayPauseCommand {
            if isChapterCommentsPresented {
                focusCommentComposerIfNeeded()
                return
            }
            guard !isChapterPickerPresented else { return }
            if viewModel.isTimelinePreviewActive {
                viewModel.cancelTimelinePreview()
            }
            viewModel.toggleOverlay()
        }
        .onChange(of: viewModel.isOverlayVisible) { _, visible in
            if visible {
                isJogOverlayVisible = false
                if viewModel.isTimelinePreviewActive {
                    viewModel.cancelTimelinePreview()
                }
                DispatchQueue.main.async {
                    focusedOverlayItem = ReaderHUDFocusID(row: .jumpRow, index: ReaderHUDJumpSlot.chapterPicker, id: "chapter-picker")
                }
            } else {
                focusedOverlayItem = nil
            }
        }
        .onChange(of: canOpenChapterComments) { _, _ in
            // WP-12：details / chapter context 异步到达（或章节切换）时，跳转行会多出
            // 或收起「章评」按钮。因为所有按钮改用固定语义槽位，既有焦点身份不变，
            // 正常情况下这里什么都不会发生。
            //
            // 兜底：万一焦点身份指向的按钮已不存在（例如将来又加了新的条件按钮），
            // 就把焦点还给跳转行的偏好项，避免 HUD 出现「焦点凭空消失」。
            guard viewModel.isOverlayVisible,
                  !isChapterPickerPresented,
                  !isChapterCommentsPresented
            else { return }
            guard let focused = focusedOverlayItem else {
                DispatchQueue.main.async {
                    guard viewModel.isOverlayVisible, focusedOverlayItem == nil else { return }
                    focusedOverlayItem = preferredHUDItem(for: .jumpRow)
                }
                return
            }
            guard !isFocusTargetAvailable(focused) else { return }
            DispatchQueue.main.async {
                guard viewModel.isOverlayVisible, focusedOverlayItem == focused else { return }
                focusedOverlayItem = preferredHUDItem(for: focused.row)
            }
        }
        .onChange(of: viewModel.currentPageIndex) { _, _ in
            // 清掉已经不在当前显示页中的解码失败记录，避免旧页残留影响新页。
            decodeFailedPageIndices = decodeFailedPageIndices.intersection(
                Set(viewModel.displayedPageIndices)
            )
            if isZoomed && viewModel.readingMode.isPaged {
                resetZoom()
            }
        }
        .onChange(of: viewModel.currentChapterFlatIndex) { _, _ in
            resetZoom()
            decodeFailedPageIndices.removeAll()
        }
        .onChange(of: viewModel.readingMode) { _, _ in
            resetZoom()
        }
        .onExitCommand {
            if isChapterPickerPresented {
                isChapterPickerPresented = false
            } else if isChapterCommentsPresented {
                isChapterCommentsPresented = false
                commentComposerState = CommentComposerState(isAvailable: false, isFocused: false)
            } else if viewModel.isTimelinePreviewActive {
                viewModel.cancelTimelinePreview()
            } else if viewModel.isOverlayVisible {
                viewModel.isOverlayVisible = false
            } else if isZoomed {
                resetZoom()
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

    /// 章评界面内单击一次 Play/Pause 就把焦点移到评论输入框。
    private func focusCommentComposerIfNeeded() {
        guard commentComposerState.isAvailable, !commentComposerState.isFocused else { return }
        commentComposerFocusRequest = CommentComposerFocusRequest()
    }

    // MARK: - Main Canvas

    private func updateDecodeFailure(_ failed: Bool, for pageIndex: Int) {
        if failed {
            decodeFailedPageIndices.insert(pageIndex)
        } else {
            decodeFailedPageIndices.remove(pageIndex)
        }
    }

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
        // ORCH-02：在 body 作用域读取 viewModel.pageState(at:)（@Observable），
        // 显式建立 OnlineReaderView 对 pageStates 的依赖；若放在 GeometryReader
        // 闭包内，当前页异步从 idle→loading→failed 时父视图可能不重新求值，
        // updateUIView 就不会把新的失败态同步给 UIKit，select 重试会静默失效。
        // 解码失败（VM 仍是 .loaded）由子视图上报到 decodeFailedPageIndices，一并纳入。
        let failedPageIndices = indices.filter { pageIndex in
            if case .failed = viewModel.pageState(at: pageIndex) {
                return true
            }
            return decodeFailedPageIndices.contains(pageIndex)
        }
        let effectiveScale: CGFloat = isZoomed ? zoomedScale : 1.0
        let effectiveOffset: CGSize = isZoomed ? zoomPanOffset : .zero

        return GeometryReader { proxy in
            let canvasSize = proxy.size
            ZStack {
                Group {
                    if indices.count == 2 {
                        let leftIndex = viewModel.readingMode.isSpreadRightToLeft ? indices[1] : indices[0]
                        let rightIndex = viewModel.readingMode.isSpreadRightToLeft ? indices[0] : indices[1]
                        HStack(spacing: 0) {
                            ReaderPageImageView(
                                viewModel: viewModel,
                                pageIndex: leftIndex,
                                maxPixelSize: 3840,
                                alignment: .trailing,
                                onDecodeFailureChange: { failed in
                                    updateDecodeFailure(failed, for: leftIndex)
                                }
                            )
                            .id(leftIndex)
                            ReaderPageImageView(
                                viewModel: viewModel,
                                pageIndex: rightIndex,
                                maxPixelSize: 3840,
                                alignment: .leading,
                                onDecodeFailureChange: { failed in
                                    updateDecodeFailure(failed, for: rightIndex)
                                }
                            )
                            .id(rightIndex)
                        }
                    } else if let singleIndex = indices.first {
                        let targetWidth = viewModel.readingMode.isSinglePage
                            ? min(canvasSize.width, max(240, floor(canvasSize.width * CGFloat(viewModel.webtoonWidthRatio))))
                            : canvasSize.width
                        ReaderPageImageView(
                            viewModel: viewModel,
                            pageIndex: singleIndex,
                            maxPixelSize: 3840,
                            alignment: .center,
                            onDecodeFailureChange: { failed in
                                updateDecodeFailure(failed, for: singleIndex)
                            }
                        )
                        .id(singleIndex)
                        .frame(width: targetWidth, height: canvasSize.height)
                        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .center)
                    }
                }
                .frame(width: canvasSize.width, height: canvasSize.height)
                .scaleEffect(effectiveScale, anchor: .center)
                .offset(effectiveOffset)
                .clipped()
                .animation(.easeOut(duration: 0.2), value: isZoomed)

                #if canImport(UIKit)
                PagedReaderControlOverlay(
                    isPagedTurnRightToLeft: viewModel.isPagedTurnRightToLeft,
                    scrollDirection: viewModel.scrollDirection,
                    isJogWheelEnabled: viewModel.isJogWheelEnabled,
                    isControlsLocked: isControlsLocked,
                    isZoomed: isZoomed,
                    isTimelinePreviewActive: viewModel.isTimelinePreviewActive,
                    onPreviousPage: {
                        Task { await viewModel.goToPreviousPage() }
                    },
                    onNextPage: {
                        Task { await viewModel.goToNextPage() }
                    },
                    failedPageIndices: failedPageIndices,
                    onRetryPage: { pageIndex in
                        // ORCH-02：复用既有 retryPage(at:)，不新增加载路径。
                        viewModel.retryPage(at: pageIndex)
                    },
                    onToggleOverlay: {
                        if viewModel.isTimelinePreviewActive {
                            viewModel.cancelTimelinePreview()
                        }
                        viewModel.toggleOverlay()
                    },
                    onToggleZoom: {
                        toggleZoom()
                    },
                    onZoomPanDelta: { delta in
                        guard isZoomed else { return }
                        zoomPanOffset = clampedPagedPanOffset(
                            CGSize(
                                width: zoomPanOffset.width + delta.width,
                                height: zoomPanOffset.height + delta.height
                            ),
                            indices: indices,
                            in: canvasSize
                        )
                    },
                    onZoomStepPan: { delta in
                        guard isZoomed else { return }
                        withAnimation(.easeOut(duration: 0.16)) {
                            zoomPanOffset = clampedPagedPanOffset(
                                CGSize(
                                    width: zoomPanOffset.width + delta.width,
                                    height: zoomPanOffset.height + delta.height
                                ),
                                indices: indices,
                                in: canvasSize
                            )
                        }
                    },
                    onJogStep: { delta in
                        handleJogStep(delta)
                    },
                    onJogEnded: {
                        scheduleJogOverlayHide()
                    },
                    onTimelinePreviewStep: { delta in
                        viewModel.stepTimelinePreview(by: delta)
                    },
                    onConfirmTimelinePreview: {
                        resetZoom()
                        viewModel.confirmTimelinePreviewJump()
                    }
                )
                .ignoresSafeArea()
                #endif

                if !isControlsLocked && !viewModel.isTimelinePreviewActive {
                    bottomPageStatusPill(
                        label: pageIndicatorLabel(for: indices),
                        showsNextPageArrow: indices.last.map { $0 + 1 < viewModel.totalPages } ?? false
                    )
                }

            }
            .frame(width: canvasSize.width, height: canvasSize.height)
        }
        .ignoresSafeArea()
    }

    private func pageIndicatorLabel(for indices: [Int]) -> String {
        if indices.count == 2 {
            // 页码按屏幕从左到右的视觉顺序显示：右左双页时大页码在左侧。
            // 下一页箭头跟随 pagedDirection（双页模式可独立覆盖），所以「2-1 + 向左箭头」
            // 属于预期组合：页码表示物理版面顺序，箭头表示翻页手势方向。
            let orderedIndices = viewModel.readingMode.isSpreadRightToLeft
                ? [indices[1], indices[0]]
                : indices
            return "\(orderedIndices[0] + 1)-\(orderedIndices[1] + 1) / \(viewModel.totalPages)"
        }
        return "\(viewModel.currentDisplayPageNumber) / \(viewModel.totalPages)"
    }

    /// 与遥控器手势判定保持一致，指示滑向下一页时手指应移动的方向。
    private var nextPageSwipeArrowSystemName: String {
        if viewModel.readingMode == .webtoon {
            return viewModel.scrollDirection == .natural ? "arrow.up" : "arrow.down"
        }
        // 左右箭头只跟随阅读界面的翻页方向设置，不受触控板自然/传统滚动设置影响。
        return viewModel.pagedDirection == .leftToRight ? "arrow.left" : "arrow.right"
    }

    private func bottomPageStatusPill(label: String, showsNextPageArrow: Bool) -> some View {
        VStack {
            Spacer()
            HStack(alignment: .bottom, spacing: 10) {
                Spacer()
                if isZoomed {
                    Text(
                        appViewModel.showHelperCaptions
                            ? String(format: "%.1fx · 返回取消放大", Double(zoomedScale))
                            : String(format: "%.1fx", Double(zoomedScale))
                    )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color.blue.opacity(0.75), in: Capsule())
                }
                VStack(spacing: 6) {
                    if showsNextPageArrow {
                        Image(systemName: nextPageSwipeArrowSystemName)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 32, height: 22)
                            .background(.black.opacity(0.65), in: Capsule())
                    }
                    Text(label)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.65), in: Capsule())
                }
            }
            .padding(28)
        }
        .allowsHitTesting(false)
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
                isZoomed: isZoomed,
                zoomScale: zoomedScale,
                isTimelinePreviewActive: viewModel.isTimelinePreviewActive,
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
                    if viewModel.isTimelinePreviewActive {
                        viewModel.cancelTimelinePreview()
                    }
                    viewModel.toggleOverlay()
                },
                onToggleZoom: {
                    toggleZoom()
                },
                onJogStep: { delta in
                    handleJogStep(delta)
                },
                onJogEnded: {
                    scheduleJogOverlayHide()
                },
                onTimelinePreviewStep: { delta in
                    viewModel.stepTimelinePreview(by: delta)
                },
                onConfirmTimelinePreview: {
                    resetZoom()
                    viewModel.confirmTimelinePreviewJump()
                },
                onNextChapter: {
                    Task { await viewModel.nextChapter() }
                },
                onPreviousChapter: {
                    Task { await viewModel.previousChapter(jumpToLastPage: true) }
                },
                onRetryPage: { pageIndex in
                    // ORCH-02：复用既有 retryPage(at:)，不新增加载路径。
                    viewModel.retryPage(at: pageIndex)
                }
            )
            .ignoresSafeArea()

            if !isControlsLocked && !viewModel.isTimelinePreviewActive {
                bottomPageStatusPill(
                    label: "\(viewModel.currentDisplayPageNumber) / \(viewModel.totalPages)",
                    showsNextPageArrow: viewModel.currentPageIndex + 1 < viewModel.totalPages
                )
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
                    .id(page.index)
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
            if case .idle = viewModel.pageState(at: pageIndex) {
                viewModel.ensurePageLoaded(at: pageIndex)
            }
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

    // MARK: - Zoom Helpers

    private func toggleZoom() {
        if isZoomed {
            resetZoom()
        } else {
            zoomPanOffset = .zero
            isZoomed = true
        }
    }

    private func resetZoom() {
        zoomPanOffset = .zero
        isZoomed = false
    }

    private func clampedPagedPanOffset(
        _ proposed: CGSize,
        indices: [Int],
        in canvasSize: CGSize
    ) -> CGSize {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return .zero }

        if indices.count == 2 {
            let leftIndex = viewModel.readingMode.isSpreadRightToLeft ? indices[1] : indices[0]
            let rightIndex = viewModel.readingMode.isSpreadRightToLeft ? indices[0] : indices[1]
            let slotSize = CGSize(width: canvasSize.width / 2, height: canvasSize.height)
            let leftSize = fittedImageSize(forPageAt: leftIndex, in: slotSize)
            let rightSize = fittedImageSize(forPageAt: rightIndex, in: slotSize)

            let maxPositiveX = max(0, leftSize.width * zoomedScale - canvasSize.width / 2)
            let maxNegativeX = max(0, rightSize.width * zoomedScale - canvasSize.width / 2)
            let spreadHeight = max(leftSize.height, rightSize.height)
            let maxY = max(0, (spreadHeight * zoomedScale - canvasSize.height) / 2)

            return CGSize(
                width: min(maxPositiveX, max(-maxNegativeX, proposed.width)),
                height: min(maxY, max(-maxY, proposed.height))
            )
        }

        if let singleIndex = indices.first {
            let singleContainerWidth = viewModel.readingMode.isSinglePage
                ? min(canvasSize.width, max(240, floor(canvasSize.width * CGFloat(viewModel.webtoonWidthRatio))))
                : canvasSize.width
            let fitted = fittedImageSize(
                forPageAt: singleIndex,
                in: CGSize(width: singleContainerWidth, height: canvasSize.height)
            )
            let maxX = max(0, (fitted.width * zoomedScale - canvasSize.width) / 2)
            let maxY = max(0, (fitted.height * zoomedScale - canvasSize.height) / 2)
            return CGSize(
                width: min(maxX, max(-maxX, proposed.width)),
                height: min(maxY, max(-maxY, proposed.height))
            )
        }

        return .zero
    }

    private func fittedImageSize(forPageAt pageIndex: Int, in containerSize: CGSize) -> CGSize {
        guard containerSize.width > 0, containerSize.height > 0 else { return .zero }
        let rawAspect = viewModel.pageAspectRatios[pageIndex] ?? 0.72
        let aspect = CGFloat((rawAspect.isFinite && rawAspect > 0) ? rawAspect : 0.72)
        let containerAspect = containerSize.width / containerSize.height
        if aspect > containerAspect {
            return CGSize(width: containerSize.width, height: containerSize.width / aspect)
        }
        return CGSize(width: containerSize.height * aspect, height: containerSize.height)
    }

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
                            .fill(Color.blue)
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
        if viewModel.isArcTimelinePreviewEnabled {
            isJogOverlayVisible = false
            jogHideTask?.cancel()
            if viewModel.isTimelinePreviewActive {
                viewModel.stepTimelinePreview(by: delta)
            } else {
                let target = max(0, min(viewModel.pages.count - 1, viewModel.currentPageIndex + delta))
                viewModel.beginTimelinePreview(initialPageIndex: target)
            }
            return
        }
        let target = max(0, min(viewModel.pages.count - 1, viewModel.currentPageIndex + delta))
        viewModel.jumpToPage(target)
        isJogOverlayVisible = true
        scheduleJogOverlayHide()
    }

    private func scheduleJogOverlayHide() {
        guard !viewModel.isArcTimelinePreviewEnabled else { return }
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

    private func hudRowLabel(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: 176, alignment: .leading)
    }

    private var bottomHUD: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                hudRowLabel("跳转进度：")

                Button {
                    Task { await viewModel.previousChapter() }
                } label: {
                    Label("上一话", systemImage: "backward.end.fill")
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(TVPillButtonStyle(horizontalPadding: 18, minWidth: 204, minHeight: 62))
                .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .jumpRow, index: ReaderHUDJumpSlot.previousChapter, id: "prev-ch"))
                .disabled(!viewModel.hasPreviousChapter)

                Button {
                    isChapterPickerPresented = true
                } label: {
                    Label("章节目录", systemImage: "list.bullet")
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(TVPillButtonStyle(isSelected: true, horizontalPadding: 18, minWidth: 204, minHeight: 62))
                .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .jumpRow, index: ReaderHUDJumpSlot.chapterPicker, id: "chapter-picker"))

                Button {
                    Task { await viewModel.nextChapter() }
                } label: {
                    HStack(spacing: 8) {
                        Text("下一话")
                        Image(systemName: "forward.end.fill")
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(TVPillButtonStyle(horizontalPadding: 18, minWidth: 204, minHeight: 62))
                .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .jumpRow, index: ReaderHUDJumpSlot.nextChapter, id: "next-ch"))
                .disabled(!viewModel.hasNextChapter)

                if canOpenChapterComments {
                    Button {
                        // 提前按源能力初始化可发送状态：进入评论后单击 Play/Pause 时
                        // 立即就能把焦点移到评论输入框，不必等回调到达。
                        let canSend: Bool = {
                            guard let details = viewModel.details,
                                  let chapter = viewModel.currentChapterContext,
                                  let source = appViewModel.sourceDescriptor(forKey: details.sourceKey) else {
                                return false
                            }
                            return source.supportsSendingComment(in: .chapter(episodeId: chapter.chapterId))
                        }()
                        commentComposerState = CommentComposerState(isAvailable: canSend, isFocused: false)
                        isChapterCommentsPresented = true
                    } label: {
                        Label("章评", systemImage: "bubble.right")
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(TVPillButtonStyle(horizontalPadding: 18, minWidth: 204, minHeight: 62))
                    .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .jumpRow, index: ReaderHUDJumpSlot.chapterComments, id: "ch-comments"))
                }

                Button {
                    viewModel.setJogWheelEnabled(!viewModel.isJogWheelEnabled)
                } label: {
                    Label(
                        viewModel.isJogWheelEnabled ? "圆环时间线：开启" : "圆环时间线：关闭",
                        systemImage: "dial.medium"
                    )
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(TVPillButtonStyle(isSelected: viewModel.isJogWheelEnabled, tint: .blue, horizontalPadding: 16, minHeight: 62))
                .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .jumpRow, index: ReaderHUDJumpSlot.jogToggle, id: "jog-toggle"))

                if viewModel.isJogWheelEnabled {
                    Button {
                        viewModel.setArcTimelinePreviewEnabled(!viewModel.isArcTimelinePreviewEnabled)
                    } label: {
                        Label(
                            viewModel.isArcTimelinePreviewEnabled ? "时间线预览：开启" : "时间线预览：关闭",
                            systemImage: "photo.on.rectangle.angled"
                        )
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: viewModel.isArcTimelinePreviewEnabled, tint: .blue, horizontalPadding: 16, minHeight: 62))
                    .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .jumpRow, index: ReaderHUDJumpSlot.jogPreviewToggle, id: "jog-preview-toggle"))
                }

                Spacer()
            }
            .tvFullWidthFocusSection()

            HStack(spacing: 14) {
                hudRowLabel("阅读模式：")

                ForEach(Array(ReaderModeCategory.allCases.enumerated()), id: \.element) { idx, category in
                    Button {
                        viewModel.selectModeCategory(category)
                    } label: {
                        Text(category.displayName)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(TVPillButtonStyle(
                        isSelected: viewModel.readingModeCategory == category,
                        tint: .blue,
                        horizontalPadding: 18,
                        minWidth: 204,
                        minHeight: 62
                    ))
                    .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .readingModeRow, index: idx, id: category.rawValue))
                }

                Spacer()
            }
            .tvFullWidthFocusSection()

            HStack(spacing: 14) {
                hudRowLabel(viewModel.readingModeCategory.isPaged ? "翻页方向：" : "滚动方向：")

                if viewModel.readingModeCategory.isPaged {
                    ForEach(Array(PagedDirectionMode.allCases.enumerated()), id: \.element) { idx, direction in
                        Button {
                            viewModel.setPagedDirection(direction)
                        } label: {
                            Text(direction.displayName)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(TVPillButtonStyle(
                            isSelected: viewModel.pagedDirection == direction,
                            tint: .blue,
                            horizontalPadding: 18,
                            minWidth: 204,
                            minHeight: 62
                        ))
                        .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .scrollDirectionRow, index: idx, id: "paged-\(direction.rawValue)"))
                    }
                } else {
                    ForEach(Array(ScrollDirectionMode.allCases.enumerated()), id: \.element) { idx, direction in
                        Button {
                            viewModel.setScrollDirection(direction)
                        } label: {
                            Text(direction.displayName)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(TVPillButtonStyle(
                            isSelected: viewModel.scrollDirection == direction,
                            tint: .blue,
                            horizontalPadding: 18,
                            minWidth: 204,
                            minHeight: 62
                        ))
                        .focused($focusedOverlayItem, equals: ReaderHUDFocusID(row: .scrollDirectionRow, index: idx, id: "webtoon-\(direction.rawValue)"))
                    }
                }

                Spacer()
            }
            .tvFullWidthFocusSection()

            if viewModel.supportsPageWidthAdjustment {
                HStack(spacing: 14) {
                    hudRowLabel("图片宽度：")

                    TVWheelAdjustButton(
                        title: nil,
                        valueText: "\(Int((viewModel.webtoonWidthRatio * 100).rounded()))%",
                        canDecrement: viewModel.webtoonWidthRatio > 0.301,
                        canIncrement: viewModel.webtoonWidthRatio < 0.999,
                        tint: .blue,
                        focusBinding: $focusedOverlayItem,
                        focusID: ReaderHUDFocusID(row: .webtoonWidthRow, index: 0, id: "webtoon-width-wheel")
                    ) { delta in
                        viewModel.setWebtoonWidthRatio(viewModel.webtoonWidthRatio + Double(delta) * 0.05)
                    }

                    Spacer()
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
        if viewModel.supportsPageWidthAdjustment {
            rows.append(.webtoonWidthRow)
        }
        return rows
    }

    /// 判断一个焦点身份当前是否仍对应一个真实存在的 HUD 控件。
    /// 条件按钮（章评 / 图片宽度行）出现或消失时用来校验焦点，不做任何排布决策。
    private func isFocusTargetAvailable(_ item: ReaderHUDFocusID) -> Bool {
        switch item.row {
        case .topHUD:
            return item.id == "close"
        case .jumpRow:
            switch item.id {
            case "prev-ch", "chapter-picker", "next-ch", "jog-toggle":
                return true
            case "jog-preview-toggle":
                return viewModel.isJogWheelEnabled
            case "ch-comments":
                return canOpenChapterComments
            default:
                return false
            }
        case .readingModeRow:
            return ReaderModeCategory.allCases.contains { $0.rawValue == item.id }
        case .scrollDirectionRow:
            if viewModel.readingModeCategory.isPaged {
                return PagedDirectionMode.allCases.contains { "paged-\($0.rawValue)" == item.id }
            }
            return ScrollDirectionMode.allCases.contains { "webtoon-\($0.rawValue)" == item.id }
        case .webtoonWidthRow:
            return viewModel.supportsPageWidthAdjustment && item.id == "webtoon-width-wheel"
        }
    }

    private func preferredHUDItem(for row: ReaderHUDFocusRow) -> ReaderHUDFocusID? {
        switch row {
        case .topHUD:
            return ReaderHUDFocusID(row: .topHUD, index: 0, id: "close")
        case .jumpRow:
            return ReaderHUDFocusID(row: .jumpRow, index: ReaderHUDJumpSlot.chapterPicker, id: "chapter-picker")
        case .readingModeRow:
            let categories = ReaderModeCategory.allCases
            if let idx = categories.firstIndex(of: viewModel.readingModeCategory) {
                return ReaderHUDFocusID(row: .readingModeRow, index: idx, id: categories[idx].rawValue)
            }
            return ReaderHUDFocusID(row: .readingModeRow, index: 0, id: categories[0].rawValue)
        case .scrollDirectionRow:
            if viewModel.readingModeCategory.isPaged {
                let dirs = PagedDirectionMode.allCases
                if let idx = dirs.firstIndex(of: viewModel.pagedDirection) {
                    return ReaderHUDFocusID(row: .scrollDirectionRow, index: idx, id: "paged-\(dirs[idx].rawValue)")
                }
                return ReaderHUDFocusID(row: .scrollDirectionRow, index: 0, id: "paged-\(dirs[0].rawValue)")
            } else {
                let dirs = ScrollDirectionMode.allCases
                if let idx = dirs.firstIndex(of: viewModel.scrollDirection) {
                    return ReaderHUDFocusID(row: .scrollDirectionRow, index: idx, id: "webtoon-\(dirs[idx].rawValue)")
                }
                return ReaderHUDFocusID(row: .scrollDirectionRow, index: 0, id: "webtoon-\(dirs[0].rawValue)")
            }
        case .webtoonWidthRow:
            return ReaderHUDFocusID(row: .webtoonWidthRow, index: 0, id: "webtoon-width-wheel")
        }
    }

    private var canOpenChapterComments: Bool {
        guard let source = appViewModel.sourceDescriptor(forKey: viewModel.sourceKey) else {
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
    /// ORCH-02：解码失败/恢复时上报父视图，使父视图能把「解码失败」纳入统一的
    /// 可重试失败态。默认空实现，不影响其它调用路径。
    var onDecodeFailureChange: ((Bool) -> Void)? = nil

    #if canImport(CoreGraphics)
    @State private var cgImage: CGImage?
    #endif
    @State private var decodeFailed = false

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
            } else if decodeFailed {
                decodeFailurePlaceholder
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    private var decodeFailurePlaceholder: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title)
                .foregroundStyle(.orange)
            Text("第 \(pageIndex + 1) 页解码失败")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("重试该页") {
                viewModel.retryPage(at: pageIndex)
            }
            .buttonStyle(TVPillButtonStyle(isSelected: true))
        }
        .padding(40)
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
        // Drop any bitmap from the previous page/state before a new decode begins so a
        // preloaded `.loaded` page never flashes the outgoing page while it is decoding.
        cgImage = nil
        decodeFailed = false
        onDecodeFailureChange?(false)
        guard case .loaded = loadState else { return }
        let decoded = await viewModel.downsampledPageImage(at: pageIndex, maxPixelSize: maxPixelSize)
        guard !Task.isCancelled else { return }
        if let decoded {
            cgImage = decoded
            decodeFailed = false
            onDecodeFailureChange?(false)
            let ratio = Double(decoded.width) / Double(max(1, decoded.height))
            viewModel.updatePageAspectRatio(ratio, forPageAt: pageIndex)
        } else {
            // Decode failure must show a placeholder, never the previous page's bitmap.
            cgImage = nil
            decodeFailed = true
            onDecodeFailureChange?(true)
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
    let focusComposerRequest: CommentComposerFocusRequest?
    let onComposerStateChange: (CommentComposerState) -> Void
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
                    // 保持进入评论时焦点默认落在“关闭”按钮上；返回键直接关闭评论，
                    // 单击 Play/Pause 才把焦点移到评论输入框。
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
                    episodeId: episodeId,
                    handleExitCommand: false,
                    focusComposerRequest: focusComposerRequest,
                    onComposerStateChange: onComposerStateChange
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
