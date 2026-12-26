import SwiftUI
import VeneraCore

private enum ComicDetailFocusRow: Hashable {
    case actions
    case descriptionMore
    case tagGroup(Int)
    case chaptersHeader
    case chapterGroups
    case chaptersGrid
    case thumbnailsMore
    case recommendShelf
}

/// Comic detail view displaying cover, metadata, tags, favorite/like/rating actions,
/// chapter grid (flat & grouped), comments sheet entry, and recommendations.
/// Strictly pure-online: omits any offline download button.
struct ComicDetailView: View {
    let appViewModel: AppViewModel
    let onSelectComic: (Comic) -> Void
    var onSearchTag: ((String) -> Void)? = nil

    @Environment(ReaderPresenter.self) private var readerPresenter
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: ComicDetailViewModel

    @State private var isCommentsPresented = false
    @State private var isFolderPickerPresented = false
    @State private var isRatingSheetPresented = false
    @State private var isDescriptionSheetPresented = false
    private typealias ComicDetailFocusID = TVRowFocusItem<ComicDetailFocusRow>
    @FocusState private var focusedItem: ComicDetailFocusID?

    // WP-05: the default read-button focus is applied at most once, and only while the
    // user has not directed focus anywhere. These flags are deliberately @State so the
    // deferred focus write can be re-checked before it lands.
    @State private var didScheduleInitialFocus = false
    @State private var userDidChangeFocus = false
    /// 已尝试补设焦点的次数。
    ///
    /// 为什么是计数而不是布尔：`details` 与 `canToggleFavorite` 先后到位，
    /// 第一次 settle 时收藏按钮可能还没插入，那一次不算数；需要允许后续
    /// 布局稳定信号再补一次。用上限防止无限重试。
    @State private var settleAttempts = 0
    private static let maxSettleAttempts = 4
    private static let primaryReadFocusID = ComicDetailFocusID(row: .actions, index: 0, id: "read")

    /// 操作按钮的统一最小宽度（C6 真正根因的修复）。
    ///
    /// 阅读按钮文字会在三个阶段之间变化：「加载章节中…」(6) /「开始阅读」(4) /
    /// 「继续阅读 · 第 N 话」(13)。`TVPillButtonStyle` 的 `minWidth` 默认是 nil，
    /// 所以按钮宽度会跟着文字变——文字一变窄，HStack 重排，右侧按钮整体左移，
    /// 视图几何变化触发 Focus Engine 重新解析，焦点就从「阅读」被挪到「收藏」。
    ///
    /// 固定最小宽度后布局不再随加载状态变化，焦点自然稳定。
    /// 这比前三轮「事后补设焦点」可靠：不制造问题，比修复问题好。
    private static let actionButtonMinWidth: CGFloat = 220

    init(
        appViewModel: AppViewModel,
        comicId: String,
        sourceKey: String,
        initialComic: Comic? = nil,
        onSelectComic: @escaping (Comic) -> Void,
        onSearchTag: ((String) -> Void)? = nil
    ) {
        self.appViewModel = appViewModel
        self.onSelectComic = onSelectComic
        self.onSearchTag = onSearchTag
        _viewModel = State(
            initialValue: appViewModel.makeComicDetailViewModel(
                comicId: comicId,
                sourceKey: sourceKey,
                initialComic: initialComic
            )
        )
    }

    var body: some View {
        Group {
            if let error = viewModel.errorMessage, viewModel.details == nil {
                TVErrorRetryView(message: error) {
                    Task { await viewModel.load() }
                }
            } else {
                detailScrollContent
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            if viewModel.details == nil {
                await viewModel.load()
            } else {
                await viewModel.refreshHistory()
            }
            if let details = viewModel.details {
                appViewModel.metadataEnricher.recordLoadedDetails(details)
            }
            scheduleInitialFocusIfNeeded()
            // 兜底：即使 canToggleFavorite 从未变化（一直是 true 或一直是 false），
            // 也要在 load() 完整结束后补设一次——此时布局必然已稳定。
            settleInitialFocusIfNeeded()
        }
        .onAppear {
            scheduleInitialFocusIfNeeded()
        }
        .onChange(of: viewModel.details != nil) { _, hasDetails in
            if hasDetails {
                settleInitialFocusIfNeeded()
            }
        }
        // source 到位会改变 canToggleFavorite，进而插入/移除收藏按钮——
        // 这正是首次进入焦点被冲掉的原因（C6）。以它作为「布局稳定」信号补设焦点。
        .onChange(of: viewModel.canToggleFavorite) { _, _ in
            settleInitialFocusIfNeeded()
        }
        .fullScreenCover(isPresented: $isCommentsPresented) {
            if let details = viewModel.details {
                CommentsView(
                    appViewModel: appViewModel,
                    comic: details
                )
                .tvModalBackdrop()
            }
        }
        .fullScreenCover(isPresented: $isFolderPickerPresented) {
            FavoriteFolderPickerSheet(
                appViewModel: appViewModel,
                viewModel: viewModel
            )
            .tvModalBackdrop()
        }
        .fullScreenCover(isPresented: $isRatingSheetPresented) {
            StarRatingSheet(viewModel: viewModel)
                .tvModalBackdrop()
        }
        .fullScreenCover(isPresented: $isDescriptionSheetPresented) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("作品简介")
                            .font(.title2.weight(.bold))
                        Text(viewModel.details?.description ?? "")
                            .font(.body)
                    }
                    .padding(60)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toolbar(.hidden, for: .navigationBar)
            }
            .tvModalBackdrop()
            .onExitCommand {
                isDescriptionSheetPresented = false
            }
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { viewModel.actionMessage != nil },
                set: { if !$0 { viewModel.actionMessage = nil } }
            )
        ) {
            Button("确定", role: .cancel) {
                viewModel.actionMessage = nil
            }
        } message: {
            Text(viewModel.actionMessage ?? "")
        }
    }

    private var detailScrollContent: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 40) {
                    heroHeaderSection
                        .id("detail-top")

                    if let details = viewModel.details {
                        if let desc = details.description, !desc.isEmpty {
                            descriptionSection(desc)
                        }

                        if !details.tagGroups.isEmpty {
                            tagsSection(details.tagGroups)
                        }

                        chaptersSection(details: details)

                        if !viewModel.thumbnails.isEmpty {
                            thumbnailsSection
                        }

                        if let recommend = details.recommend, !recommend.isEmpty {
                            recommendSection(recommend)
                        }
                    } else if viewModel.isLoading {
                        HStack(spacing: 14) {
                            ProgressView()
                            Text("正在加载简介与章节列表…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, TVLayout.horizontalPadding)
                    }
                }
                .padding(.vertical, TVLayout.verticalPadding)
            }
            .onChange(of: focusedItem) { _, newValue in
                // 只有「焦点真的离开 actions 行」才算用户主动导航。
                //
                // 原实现把「任何非 primaryReadFocusID 的焦点」都判成用户操作，
                // 于是 Focus Engine 在按钮插入时把焦点自动恢复/挪到同行的收藏按钮，
                // 也会被误记为用户意图，userDidChangeFocus 被永久置 true，
                // 后续任何补设都被 guard 掉——这正是「焦点停在收藏且再也回不去」的根因。
                //
                // 同一行内（row == .actions）的焦点变化属于布局抖动的副作用，不记为用户意图。
                if let newValue, newValue.row != .actions {
                    userDidChangeFocus = true
                }
                if let newValue, newValue.row == .actions {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        scrollProxy.scrollTo("detail-top", anchor: .top)
                    }
                }
            }
        }
        // 用户按方向键是最可靠的「主动导航」信号。
        // 之前仅靠 onChange(of: focusedItem) 判断，会把 Focus Engine 的自动恢复
        // 误判成用户意图（C6 的真正根因）。这里用真实按键作为权威判据。
        .onMoveCommand { _ in
            userDidChangeFocus = true
        }
        .tvRowFocusNavigation(
            focus: $focusedItem,
            orderedRows: orderedFocusRows,
            isMultiRowGrid: { $0 == .chaptersGrid },
            preferredItem: preferredFocusItem(for:)
        )
    }

    // MARK: - Hero Header & Action Bar

    private var heroHeaderSection: some View {
        HStack(alignment: .top, spacing: 44) {
            AsyncCachedImage(
                url: viewModel.displayCover,
                sourceKey: viewModel.sourceKey,
                comicId: viewModel.comicId,
                imageCache: appViewModel.imageCache,
                maxPixelSize: 900
            )
            .frame(width: 300, height: 426)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.45), radius: 22, y: 12)

            VStack(alignment: .leading, spacing: 18) {
                Text(viewModel.displayTitle)
                    .font(.title.weight(.bold))
                    .lineLimit(3)

                if let subtitle = viewModel.displaySubtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }

                metadataGrid

                actionButtonsBar
                    .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, TVLayout.horizontalPadding)
        .tvFullWidthFocusSection()
    }

    private var metadataGrid: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let sourceName = viewModel.source?.name {
                Label("来源：\(sourceName)", systemImage: "puzzlepiece.extension")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let author = viewModel.details?.findAuthor() {
                Label("作者：\(author)", systemImage: "person")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let uploader = viewModel.details?.findUploaderOrGroupText(),
               uploader != viewModel.details?.findAuthor() {
                Label("上传 / 汉化组：\(uploader)", systemImage: "person.badge.shield.checkmark")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let status = viewModel.details?.findStatusText() {
                Label("状态：\(status)", systemImage: "dot.radiowaves.left.and.right")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let updated = viewModel.details?.findDisplayUpdateText() {
                Label(updated.hasPrefix("更新") ? updated : "更新：\(updated)", systemImage: "calendar")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let uploadTime = viewModel.details?.uploadTime?.trimmingCharacters(in: .whitespacesAndNewlines),
               !uploadTime.isEmpty,
               uploadTime != viewModel.details?.findDisplayUpdateText() {
                Label("上传时间：\(uploadTime)", systemImage: "clock")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 24) {
                if let stars = viewModel.currentRatingStars, stars > 0 {
                    Label(String(format: "%.1f 分", stars), systemImage: "star.fill")
                        .foregroundStyle(.yellow)
                }
                if let likes = viewModel.likesCount {
                    Label("\(likes) 喜欢", systemImage: viewModel.isLiked ? "heart.fill" : "heart")
                        .foregroundStyle(viewModel.isLiked ? .pink : .secondary)
                }
                if let commentsCount = viewModel.details?.commentCount {
                    Label("\(commentsCount) 条评论", systemImage: "bubble.right")
                        .foregroundStyle(.secondary)
                }
                if let pages = viewModel.details?.findPageCount() {
                    Label("\(pages) 页", systemImage: "doc.plaintext")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
        }
    }

    private var actionButtonsBar: some View {
        HStack(spacing: 18) {
            Button {
                guard viewModel.details != nil else { return }
                openPrimaryReader()
            } label: {
                primaryReadButtonLabel
            }
            .buttonStyle(TVPillButtonStyle(isSelected: true, minWidth: Self.actionButtonMinWidth))
            .focused($focusedItem, equals: ComicDetailFocusID(row: .actions, index: 0, id: "read"))

            if viewModel.canToggleFavorite {
                Button {
                    if viewModel.isMultiFolderFavorites {
                        isFolderPickerPresented = true
                    } else {
                        Task { await viewModel.toggleFavorite() }
                    }
                } label: {
                    Label(
                        viewModel.isFavorite ? "已收藏" : "收藏",
                        systemImage: viewModel.isFavorite ? "bookmark.fill" : "bookmark"
                    )
                }
                .buttonStyle(TVPillButtonStyle(isSelected: viewModel.isFavorite, tint: .blue, minWidth: Self.actionButtonMinWidth))
                .focused($focusedItem, equals: ComicDetailFocusID(row: .actions, index: 1, id: "favorite"))
                .disabled(viewModel.isUpdatingFavorite)
            }

            if viewModel.source?.supportsLikeComic == true {
                Button {
                    Task { await viewModel.toggleLike() }
                } label: {
                    Label(
                        viewModel.isLiked ? "已点赞" : "点赞",
                        systemImage: viewModel.isLiked ? "heart.fill" : "heart"
                    )
                }
                .buttonStyle(TVPillButtonStyle(isSelected: viewModel.isLiked, tint: .blue, minWidth: Self.actionButtonMinWidth))
                .focused($focusedItem, equals: ComicDetailFocusID(row: .actions, index: 2, id: "like"))
                .disabled(viewModel.isUpdatingLike)
            }

            if viewModel.source?.supportsStarRating == true {
                Button {
                    isRatingSheetPresented = true
                } label: {
                    Label("评分", systemImage: "star")
                }
                .buttonStyle(TVPillButtonStyle(minWidth: Self.actionButtonMinWidth))
                .focused($focusedItem, equals: ComicDetailFocusID(row: .actions, index: 3, id: "rating"))
            }

            if viewModel.source?.supportsComments == true || !(viewModel.details?.comments?.isEmpty ?? true) {
                Button {
                    isCommentsPresented = true
                } label: {
                    Label("评论", systemImage: "bubble.left.and.bubble.right")
                }
                .buttonStyle(TVPillButtonStyle(minWidth: Self.actionButtonMinWidth))
                .focused($focusedItem, equals: ComicDetailFocusID(row: .actions, index: 4, id: "comments"))
            }
        }
    }

    /// 「阅读」按钮内容。
    ///
    /// 章节名+页码可能很长（例如章节名里带日期）。排版规则：单行；页码后缀固定保留，
    /// 只有当这一行宽度不够时才截断章节名尾部——既保持 62pt 胶囊高度、与同排收藏/点赞
    /// 等按钮对齐，又不会把「第 x/y 页」挤掉。
    @ViewBuilder
    private var primaryReadButtonLabel: some View {
        if viewModel.details == nil && viewModel.isLoading {
            Label("加载章节中…", systemImage: "book.fill")
                .lineLimit(1)
        } else if let history = viewModel.readingHistory {
            HStack(spacing: 8) {
                Image(systemName: "book.fill")
                if let chapter = history.chapterDescription {
                    Text("继续阅读 · \(chapter)")
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text("继续阅读")
                        .lineLimit(1)
                }
                if let page = history.pageDescription {
                    Text("· \(page)")
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        } else {
            Label("开始阅读", systemImage: "book.fill")
                .lineLimit(1)
        }
    }

    /// 布局真正稳定后补设一次初始焦点（C6 修复）。
    ///
    /// 首次进入详情页时，`source` 尚未异步加载完成，`canToggleFavorite` 为 false，
    /// 收藏按钮不渲染。等 source 到位后该按钮被插入 HStack，视图树结构变化会让
    /// Focus Engine 重新解析焦点，把原本落在「阅读」上的焦点挪走。
    /// 退出再进入时 source 已缓存、无此窗口，所以表现为「只有首次进入会错」。
    ///
    /// 这里在布局稳定后强制补设一次，但只要用户已经动过焦点就不再干预。
    /// 在「布局真正稳定」后把焦点纠正到阅读按钮（C6 修复，第三轮）。
    ///
    /// 前两轮失败的教训：
    /// - 第一轮以为是「首次进入 source 未加载」的竞态，加了 settle 但只允许触发一次；
    /// - 第二轮发现真因是 onChange 把 Focus Engine 的自动恢复误判成用户操作；
    /// - 但 D4 复验仍报「首次进入 FAIL、再次进入 PASS」。
    ///
    /// 第三轮定位到剩余的真正缺口：`details` 变非 nil 时 settle 先触发一次并把
    /// `didSettleInitialFocus` 置 true，**但那一刻 canToggleFavorite 往往还是 false**，
    /// 收藏按钮尚未插入；等 canToggleFavorite 变 true、按钮插入、焦点被冲掉时，
    /// settle 已被 guard 掉，无法再纠正。这就是「首次进入必错、第二次进入对」的原因
    /// ——第二次进入时 ViewModel 状态被 SwiftUI 复用，布局一步到位，首次那次 settle 就够用。
    ///
    /// 修法：允许在「布局稳定信号」再次到来时补设一次，但用一个独立的计数上限防止
    /// 无限重试；且一旦用户真的按过方向键（onMoveCommand）就彻底停止干预。
    private func settleInitialFocusIfNeeded() {
        guard !userDidChangeFocus else { return }
        guard settleAttempts < Self.maxSettleAttempts else { return }
        settleAttempts += 1
        Task { @MainActor in
            // 让本轮布局变更先落地，再写焦点。
            await Task.yield()
            guard !userDidChangeFocus else { return }
            // 焦点为空、或漂到 actions 行其它按钮时，拉回阅读按钮。
            if focusedItem == nil {
                focusedItem = Self.primaryReadFocusID
            } else if let current = focusedItem, current.row == .actions,
                      current != Self.primaryReadFocusID {
                focusedItem = Self.primaryReadFocusID
            }
        }
    }

    /// Schedules the default read-button focus once. The deferred write re-checks both
    /// flags before landing so it cannot override a direction press that arrived between
    /// scheduling and execution.
    private func scheduleInitialFocusIfNeeded() {
        guard !didScheduleInitialFocus, focusedItem == nil, !userDidChangeFocus else { return }
        didScheduleInitialFocus = true
        Task { @MainActor in
            await Task.yield()
            guard focusedItem == nil, !userDidChangeFocus else { return }
            focusedItem = Self.primaryReadFocusID
        }
    }

    // MARK: - Description & Tags

    private func descriptionSection(_ description: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("简介")
                    .font(.title3.weight(.bold))
                Spacer()
                if description.count > 140 {
                    Button("查看全文") {
                        isDescriptionSheetPresented = true
                    }
                    .buttonStyle(TVPillButtonStyle())
                    .focused($focusedItem, equals: ComicDetailFocusID(row: .descriptionMore, index: 0, id: "desc-more"))
                }
            }
            .tvFullWidthFocusSection()

            Text(description)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(4)
        }
        .padding(.horizontal, TVLayout.horizontalPadding)
    }

    private func tagsSection(_ groups: [ComicTagGroup]) -> some View {
        let indexedGroups = Array(groups.enumerated())
        return VStack(alignment: .leading, spacing: 16) {
            Text("标签")
                .font(.title3.weight(.bold))
                .padding(.horizontal, TVLayout.horizontalPadding)

            ForEach(indexedGroups, id: \.offset) { gIdx, group in
                tagGroupRow(gIdx: gIdx, group: group)
            }
        }
    }

    private func tagGroupRow(gIdx: Int, group: ComicTagGroup) -> some View {
        let indexedTags = Array(group.tags.enumerated())
        return VStack(alignment: .leading, spacing: 10) {
            if !group.namespace.isEmpty {
                Text(group.namespace)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, TVLayout.horizontalPadding)
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(indexedTags, id: \.offset) { tIdx, tag in
                            let item = ComicDetailFocusID(row: .tagGroup(gIdx), index: tIdx, id: tag)
                            Button(tag) {
                                triggerTagSearch(tag)
                            }
                            .buttonStyle(TVPillButtonStyle())
                            .focused($focusedItem, equals: item)
                            .id(item)
                        }
                    }
                    .padding(.horizontal, TVLayout.horizontalPadding)
                    .padding(.vertical, 4)
                }
                .onChange(of: focusedItem) { _, newValue in
                    if let newValue, newValue.row == .tagGroup(gIdx) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(newValue, anchor: newValue.index == 0 ? .leading : .center)
                        }
                    }
                }
            }
            .tvFullWidthFocusSection()
        }
    }

    private func triggerTagSearch(_ tag: String) {
        let cleanTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTag.isEmpty else { return }
        if let onSearchTag {
            onSearchTag(cleanTag)
        } else {
            Task {
                await appViewModel.handlePageJump(
                    PageJumpTarget(
                        sourceKey: viewModel.sourceKey,
                        action: .search,
                        keyword: cleanTag
                    )
                )
            }
        }
    }

    // MARK: - Chapters

    private func chaptersSection(details: ComicDetails) -> some View {
        let hasGrouped = details.chapters?.isGrouped == true
        let groupNames = details.chapters?.groupNames ?? []
        let displayed = viewModel.displayedChapters()
        let activeGroupNumber: Int? = hasGrouped ? (viewModel.selectedChapterGroupIndex + 1) : nil

        return VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 18) {
                Text("章节列表（共 \(details.chapters?.totalCount ?? 0) 话）")
                    .font(.title3.weight(.bold))

                Spacer()

                Button {
                    viewModel.reverseChapterOrder.toggle()
                } label: {
                    Label(
                        viewModel.reverseChapterOrder ? "倒序排列" : "正序排列",
                        systemImage: "arrow.up.arrow.down"
                    )
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedItem, equals: ComicDetailFocusID(row: .chaptersHeader, index: 0, id: "reverse-order"))
            }
            .padding(.horizontal, TVLayout.horizontalPadding)
            .tvFullWidthFocusSection()

            if hasGrouped && !groupNames.isEmpty {
                chapterGroupsBar(groupNames: groupNames)
            }

            if displayed.isEmpty {
                Text("该作品暂无分话列表，可直接点击「开始阅读」浏览。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, TVLayout.horizontalPadding)
            } else {
                chaptersGridView(displayed: displayed, activeGroupNumber: activeGroupNumber)
            }
        }
    }

    private func chapterGroupsBar(groupNames: [String]) -> some View {
        let indexedNames = Array(groupNames.enumerated())
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(indexedNames, id: \.offset) { idx, name in
                        let item = ComicDetailFocusID(row: .chapterGroups, index: idx, id: "\(idx)")
                        Button(name) {
                            viewModel.selectedChapterGroupIndex = idx
                        }
                        .buttonStyle(TVPillButtonStyle(
                            isSelected: viewModel.selectedChapterGroupIndex == idx,
                            tint: .blue
                        ))
                        .focused($focusedItem, equals: item)
                        .id(item)
                    }
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .padding(.vertical, 4)
            }
            .onChange(of: focusedItem) { _, newValue in
                if let newValue, newValue.row == .chapterGroups {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(newValue, anchor: newValue.index == 0 ? .leading : .center)
                    }
                }
            }
        }
        .tvFullWidthFocusSection()
    }

    private func chaptersGridView(
        displayed: [(number: Int, chapter: ComicChapter)],
        activeGroupNumber: Int?
    ) -> some View {
        let indexedEntries = Array(displayed.enumerated())
        return LazyVGrid(columns: TVLayout.chapterGridColumns, spacing: 20) {
            ForEach(indexedEntries, id: \.element.number) { dIdx, entry in
                let isRead = viewModel.isChapterRead(
                    chapterNumber: entry.number,
                    groupNumber: activeGroupNumber
                )
                Button {
                    openReader(
                        chapterNumber: entry.number,
                        pageNumber: 1,
                        groupNumber: activeGroupNumber
                    )
                } label: {
                    HStack(spacing: 10) {
                        Text(entry.chapter.title)
                            .font(.callout.weight(.medium))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer()
                        if isRead {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                }
                .buttonStyle(TVSurfaceCardButtonStyle(isMuted: isRead))
                .focused($focusedItem, equals: ComicDetailFocusID(row: .chaptersGrid, index: dIdx, id: "\(entry.number)"))
            }
        }
        .padding(.horizontal, TVLayout.horizontalPadding)
        .tvFullWidthFocusSection()
    }

    // MARK: - Thumbnails & Recommendations

    private var thumbnailsSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("预览图")
                    .font(.title3.weight(.bold))
                Spacer()
                if viewModel.hasMoreThumbnails {
                    Button {
                        Task { await viewModel.loadMoreThumbnails() }
                    } label: {
                        if viewModel.isLoadingMoreThumbnails {
                            ProgressView()
                        } else {
                            Text("加载更多预览")
                        }
                    }
                    .buttonStyle(TVPillButtonStyle())
                    .focused($focusedItem, equals: ComicDetailFocusID(row: .thumbnailsMore, index: 0, id: "thumbs-more"))
                }
            }
            .padding(.horizontal, TVLayout.horizontalPadding)
            .tvFullWidthFocusSection()

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 24) {
                    ForEach(Array(viewModel.thumbnails.enumerated()), id: \.offset) { idx, thumb in
                        AsyncCachedImage(
                            url: thumb,
                            sourceKey: viewModel.sourceKey,
                            comicId: viewModel.comicId,
                            imageCache: appViewModel.imageCache,
                            maxPixelSize: 540
                        )
                        .frame(width: 210, height: 296)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .onAppear {
                            if idx == viewModel.thumbnails.count - 1, viewModel.hasMoreThumbnails {
                                Task { await viewModel.loadMoreThumbnails() }
                            }
                        }
                    }
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
            }
        }
    }

    private func recommendSection(_ items: [Comic]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("相关推荐")
                .font(.title3.weight(.bold))
                .padding(.horizontal, TVLayout.horizontalPadding)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: TVLayout.gridSpacing(forColumns: appViewModel.listColumnsPerRow)) {
                        ForEach(TVLayout.indexedComics(items)) { entry in
                            let cardItem = ComicDetailFocusID(row: .recommendShelf, index: entry.index, id: entry.id)
                            ComicCardView(
                                comic: entry.comic,
                                imageCache: appViewModel.imageCache,
                                showFavoriteBadge: true,
                                onSelect: { onSelectComic(entry.comic) }
                            )
                            .focused($focusedItem, equals: cardItem)
                            .id(cardItem)
                        }
                    }
                    .padding(.horizontal, TVLayout.horizontalPadding)
                    .padding(.vertical, 16)
                }
                .onChange(of: focusedItem) { _, newValue in
                    if let newValue, newValue.row == .recommendShelf && newValue.index == 0 {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(newValue, anchor: .leading)
                        }
                    }
                }
            }
            .tvFullWidthFocusSection()
        }
    }

    // MARK: - Row Focus Order

    private var orderedFocusRows: [ComicDetailFocusRow] {
        var rows: [ComicDetailFocusRow] = [.actions]
        if let details = viewModel.details {
            if let desc = details.description, desc.count > 140 {
                rows.append(.descriptionMore)
            }
            for (gIdx, group) in details.tagGroups.enumerated() where !group.tags.isEmpty {
                rows.append(.tagGroup(gIdx))
            }
            rows.append(.chaptersHeader)
            if details.chapters?.isGrouped == true, !(details.chapters?.groupNames.isEmpty ?? true) {
                rows.append(.chapterGroups)
            }
            if !viewModel.displayedChapters().isEmpty {
                rows.append(.chaptersGrid)
            }
            if !viewModel.thumbnails.isEmpty && viewModel.hasMoreThumbnails {
                rows.append(.thumbnailsMore)
            }
            if let rec = details.recommend, !rec.isEmpty {
                rows.append(.recommendShelf)
            }
        }
        return rows
    }

    private func preferredFocusItem(for row: ComicDetailFocusRow) -> ComicDetailFocusID? {
        switch row {
        case .actions:
            guard viewModel.details != nil else {
                return viewModel.canToggleFavorite
                    ? ComicDetailFocusID(row: .actions, index: 1, id: "favorite")
                    : nil
            }
            return ComicDetailFocusID(row: .actions, index: 0, id: "read")

        case .descriptionMore:
            return ComicDetailFocusID(row: .descriptionMore, index: 0, id: "desc-more")

        case .tagGroup(let gIdx):
            guard let groups = viewModel.details?.tagGroups,
                  groups.indices.contains(gIdx),
                  let first = groups[gIdx].tags.first else {
                return nil
            }
            return ComicDetailFocusID(row: .tagGroup(gIdx), index: 0, id: first)

        case .chaptersHeader:
            return ComicDetailFocusID(row: .chaptersHeader, index: 0, id: "reverse-order")

        case .chapterGroups:
            guard let names = viewModel.details?.chapters?.groupNames, !names.isEmpty else { return nil }
            let idx = names.indices.contains(viewModel.selectedChapterGroupIndex) ? viewModel.selectedChapterGroupIndex : 0
            return ComicDetailFocusID(row: .chapterGroups, index: idx, id: "\(idx)")

        case .chaptersGrid:
            guard let first = viewModel.displayedChapters().first else { return nil }
            return ComicDetailFocusID(row: .chaptersGrid, index: 0, id: "\(first.number)")

        case .thumbnailsMore:
            return viewModel.hasMoreThumbnails ? ComicDetailFocusID(row: .thumbnailsMore, index: 0, id: "thumbs-more") : nil

        case .recommendShelf:
            guard let first = viewModel.details?.recommend?.first else { return nil }
            return ComicDetailFocusID(row: .recommendShelf, index: 0, id: first.uniqueID)
        }
    }

    // MARK: - Reader Launching

    private func openPrimaryReader() {
        if let history = viewModel.readingHistory {
            openReader(
                chapterNumber: max(1, history.chapterIndex),
                pageNumber: max(1, history.pageIndex),
                groupNumber: history.groupIndex
            )
        } else {
            let groupNum: Int? = (viewModel.details?.chapters?.isGrouped == true) ? 1 : nil
            openReader(chapterNumber: 1, pageNumber: 1, groupNumber: groupNum)
        }
    }

    private func openReader(chapterNumber: Int, pageNumber: Int, groupNumber: Int?) {
        guard let details = viewModel.details else { return }
        let readerVM = appViewModel.makeReaderViewModel(
            comic: details,
            initialChapterIndex: chapterNumber,
            initialPageIndex: pageNumber,
            initialGroupIndex: groupNumber
        )
        readerPresenter.present(
            ReaderLaunchTarget(
                viewModel: readerVM,
                initialChapterNumber: chapterNumber,
                initialPageNumber: pageNumber,
                initialGroupNumber: groupNumber,
                onDismiss: {
                    await viewModel.refreshHistory()
                }
            )
        )
    }
}

// MARK: - Favorite Folder Picker Sheet

private struct FavoriteFolderPickerSheet: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: ComicDetailViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if !viewModel.isLoggedInToSource {
                    TVEmptyStateView(
                        systemImage: "person.crop.circle.badge.exclamationmark",
                        title: "尚未登录「\(viewModel.source?.name ?? viewModel.sourceKey)」",
                        message: "源内收藏夹绑定到对应漫画源账号，请先登录后再收藏。",
                        actionTitle: "前往书架页登录"
                    ) {
                        dismiss()
                        appViewModel.selectedTab = .bookshelf
                        Task {
                            await appViewModel.bookshelfViewModel.selectSource(viewModel.sourceKey)
                        }
                    }
                } else if viewModel.isLoadingFolders && viewModel.availableFolders.isEmpty {
                    ProgressView("正在加载收藏夹…")
                } else if viewModel.availableFolders.isEmpty {
                    TVEmptyStateView(
                        systemImage: "folder",
                        title: "暂无可选收藏夹",
                        message: "该账号尚未创建远程收藏夹，请先在「书架」中创建。"
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 16) {
                            ForEach(viewModel.availableFolders) { folder in
                                let isFavorited = viewModel.favoritedFolderIDs.contains(folder.id)
                                Button {
                                    Task {
                                        await viewModel.toggleFavorite(inFolder: folder.id)
                                    }
                                } label: {
                                    HStack {
                                        Text(folder.name)
                                            .font(.headline)
                                        Spacer()
                                        if isFavorited {
                                            Label("已收藏", systemImage: "checkmark.circle.fill")
                                                .foregroundStyle(.green)
                                        }
                                    }
                                    .padding(.horizontal, 28)
                                    .padding(.vertical, 20)
                                }
                                .buttonStyle(TVSurfaceCardButtonStyle(isSelected: isFavorited))
                                .disabled(viewModel.isUpdatingFavorite)
                            }
                        }
                        .padding(60)
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .onExitCommand {
                dismiss()
            }
            .task {
                if viewModel.isLoggedInToSource {
                    await viewModel.loadFavoriteFoldersForPicker()
                }
            }
        }
    }
}

// MARK: - Star Rating Sheet

private struct StarRatingSheet: View {
    @Bindable var viewModel: ComicDetailViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var halfStars: Int = 10

    var body: some View {
        NavigationStack {
            VStack(spacing: 32) {
                Text("为作品评分")
                    .font(.title2.weight(.bold))

                Text(String(format: "%.1f / 5.0 星", Double(halfStars) / 2.0))
                    .font(.title.weight(.semibold))
                    .foregroundStyle(.yellow)

                HStack(spacing: 16) {
                    ForEach(1...5, id: \.self) { star in
                        let value = star * 2
                        Button {
                            halfStars = value
                        } label: {
                            Image(systemName: halfStars >= value ? "star.fill" : (halfStars == value - 1 ? "star.leadinghalf.filled" : "star"))
                                .font(.title)
                                .foregroundStyle(.yellow)
                                .padding(14)
                        }
                        .buttonStyle(TVSurfaceCardButtonStyle(isSelected: halfStars >= value))
                    }
                }

                HStack(spacing: 16) {
                    Button("- 0.5 星") {
                        halfStars = max(0, halfStars - 1)
                    }
                    .buttonStyle(TVPillButtonStyle())

                    Button("+ 0.5 星") {
                        halfStars = min(10, halfStars + 1)
                    }
                    .buttonStyle(TVPillButtonStyle())
                }

                HStack(spacing: 24) {
                    Button("取消", role: .cancel) {
                        dismiss()
                    }
                    .buttonStyle(TVPillButtonStyle())

                    Button(viewModel.isSubmittingRating ? "提交中…" : "提交评分") {
                        Task {
                            await viewModel.submitStarRating(halfStars: halfStars)
                            dismiss()
                        }
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: true))
                    .disabled(viewModel.isSubmittingRating)
                }
            }
            .padding(60)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onExitCommand {
                dismiss()
            }
            .onAppear {
                if let existing = viewModel.currentRatingStars {
                    halfStars = max(0, min(10, Int((existing * 2.0).rounded())))
                }
            }
        }
    }
}
