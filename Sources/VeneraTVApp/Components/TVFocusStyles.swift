import SwiftUI
import VeneraCore

/// Shared tvOS Focus Engine grid constants and reusable focus button styles.
enum TVLayout {
    static let tvOverscanHorizontalInset: CGFloat = 90
    static let horizontalPadding: CGFloat = 48
    static let verticalPadding: CGFloat = 36
    static let cardSpacing: CGFloat = 36
    static let shelfSpacing: CGFloat = 36
    static let defaultCardWidth: CGFloat = 303
    /// Reserve both Apple TV overscan safe-area insets and view padding so fixed-column `LazyVGrid`s
    /// never overflow the right bezel or appear shifted to the right.
    static let usableContentWidth: CGFloat = 1920 - (tvOverscanHorizontalInset * 2) - (horizontalPadding * 2)

    static func gridSpacing(forColumns columns: Int) -> CGFloat {
        let clamped = ComicListDisplayPreferences.clampedColumnsPerRow(columns)
        switch clamped {
        case 4:
            return 36
        case 5:
            return 32
        case 6:
            return 28
        default:
            return 24
        }
    }

    static func cardWidth(forColumns columns: Int) -> CGFloat {
        let clamped = ComicListDisplayPreferences.clampedColumnsPerRow(columns)
        let spacing = gridSpacing(forColumns: clamped)
        let totalSpacing = CGFloat(clamped - 1) * spacing
        return floor((usableContentWidth - totalSpacing) / CGFloat(clamped))
    }

    static func gridContentWidth(forColumns columns: Int) -> CGFloat {
        let clamped = ComicListDisplayPreferences.clampedColumnsPerRow(columns)
        let width = cardWidth(forColumns: clamped)
        let spacing = gridSpacing(forColumns: clamped)
        return CGFloat(clamped) * width + CGFloat(max(0, clamped - 1)) * spacing
    }

    static func gridRows<T>(_ items: [T], columns: Int) -> [TVGridRowChunk<T>] {
        let clamped = ComicListDisplayPreferences.clampedColumnsPerRow(columns)
        guard !items.isEmpty else { return [] }
        var rows: [TVGridRowChunk<T>] = []
        rows.reserveCapacity((items.count + clamped - 1) / clamped)
        var start = 0
        var rowIndex = 0
        while start < items.count {
            let end = min(start + clamped, items.count)
            rows.append(TVGridRowChunk(rowIndex: rowIndex, items: Array(items[start..<end])))
            start = end
            rowIndex += 1
        }
        return rows
    }

    static func posterGridColumns(forColumns columns: Int) -> [GridItem] {
        let clamped = ComicListDisplayPreferences.clampedColumnsPerRow(columns)
        let spacing = gridSpacing(forColumns: clamped)
        let width = cardWidth(forColumns: clamped)
        return Array(
            repeating: GridItem(.fixed(width), spacing: spacing, alignment: .top),
            count: clamped
        )
    }

    static let posterGridColumns: [GridItem] = posterGridColumns(
        forColumns: ComicListDisplayPreferences.defaultColumnsPerRow
    )

    static let chapterGridColumns: [GridItem] = [
        GridItem(.adaptive(minimum: 240, maximum: 320), spacing: 24, alignment: .top)
    ]

    static func indexedComics(_ comics: [Comic]) -> [TVIndexedComic] {
        var counts: [String: Int] = [:]
        return comics.enumerated().map { idx, comic in
            let seen = counts[comic.uniqueID, default: 0]
            counts[comic.uniqueID] = seen + 1
            let rowID = seen == 0 ? comic.uniqueID : "\(comic.uniqueID)#dup\(seen)"
            return TVIndexedComic(index: idx, comic: comic, id: rowID)
        }
    }
}

/// Collision-safe identifiable wrapper for comic grids and horizontal shelves so duplicate
/// source entries cannot trigger SwiftUI `LazyVGrid` slot skipping or cell recycling glitches.
struct TVIndexedComic: Identifiable, Hashable, Sendable {
    let index: Int
    let comic: Comic
    let id: String
}

/// Generic identifiable wrapper for indexed items inside `TVComicGrid`.
struct TVIndexedItem<Element>: Identifiable {
    let index: Int
    let element: Element
    let id: String
}

/// Fixed-column row slice rendered by `TVComicGrid` so each row materializes atomically
/// with its own full-width focus section, preventing tvOS fast-swipe focus escape.
struct TVGridRowChunk<Item>: Identifiable {
    let rowIndex: Int
    let items: [Item]
    var id: Int { rowIndex }
}

/// Row-grouped comic grid for tvOS where each row is a full-width `.focusSection()`
/// `HStack` inside a `LazyVStack`, preventing unrealized-cell focus drops to the top `TabBar`.
struct TVComicGrid<Item: Identifiable, CardContent: View>: View {
    let items: [Item]
    let columns: Int
    var onReachBottom: (() -> Void)? = nil
    @ViewBuilder let cardContent: (Item) -> CardContent

    var body: some View {
        let clamped = ComicListDisplayPreferences.clampedColumnsPerRow(columns)
        let spacing = TVLayout.gridSpacing(forColumns: clamped)
        let contentWidth = TVLayout.gridContentWidth(forColumns: clamped)
        let rows = TVLayout.gridRows(items, columns: clamped)

        LazyVStack(alignment: .center, spacing: spacing) {
            ForEach(rows) { row in
                HStack(alignment: .top, spacing: spacing) {
                    ForEach(row.items) { item in
                        cardContent(item)
                    }
                }
                .frame(width: contentWidth, alignment: .leading)
                .tvFullWidthFocusSection(alignment: .center)
                .onAppear {
                    if let onReachBottom, row.rowIndex >= max(0, rows.count - 2) {
                        onReachBottom()
                    }
                }
            }
        }
        .padding(.horizontal, TVLayout.horizontalPadding)
        .padding(.vertical, 10)
    }
}

enum TVScrollResetPolicy {
    /// Returns `true` only when moving UP into a top-reset row (or entering from `nil`),
    /// or when exiting to `nil` from a top-area row — never when swiping DOWN into the grid
    /// or on transient mid-grid focus loss.
    static func shouldScrollToTop<Row: Hashable & Sendable>(
        oldValue: TVRowFocusItem<Row>?,
        newValue: TVRowFocusItem<Row>?,
        orderedRows: [Row],
        gridColumns: Int,
        isTopResetRow: (Row) -> Bool,
        isMultiRowGrid: (Row) -> Bool = { _ in false }
    ) -> Bool {
        let cols = max(1, gridColumns)
        func isInTopArea(_ item: TVRowFocusItem<Row>) -> Bool {
            guard isTopResetRow(item.row) else { return false }
            if isMultiRowGrid(item.row) {
                return item.index < cols
            }
            return true
        }

        guard let newValue else {
            if let oldValue {
                return isInTopArea(oldValue)
            }
            return false
        }

        guard isInTopArea(newValue) else {
            return false
        }

        guard let oldValue else {
            return true
        }

        if oldValue.row == newValue.row {
            return isMultiRowGrid(newValue.row) && oldValue.index >= cols
        }

        if let oldIdx = orderedRows.firstIndex(of: oldValue.row),
           let newIdx = orderedRows.firstIndex(of: newValue.row) {
            return oldIdx > newIdx
        }
        return false
    }
}

/// Identifies a focusable item inside a multi-row tvOS screen so Up/Down row transitions
/// consistently land on the row's selected item (or leftmost item when none is selected).
///
/// WP-12 注意：合成 Hashable 会把 index 一起算进身份，因此 **index 是身份的一部分，
/// 不是「显示位置」**。凡是把 index 写成依赖异步数据的表达式（例如
/// canShowExtraButton ? 4 : 3），数据一到、身份就变，.focused(_:equals:) 里保存的
/// 旧身份再也匹配不上任何视图，tvOS 侧表现为「焦点凭空消失」。
///
/// 规则：index 只能来自**与数据无关**的固定槽位；条件出现的控件要么用它自己的固定
/// 槽位，要么让后续控件的槽位保持不变（见 OnlineReaderView.ReaderHUDJumpSlot）。
struct TVRowFocusItem<Row: Hashable & Sendable>: Hashable, Sendable {
    let row: Row
    let index: Int
    let id: String

    init(row: Row, index: Int = 0, id: String = "") {
        self.row = row
        self.index = index
        self.id = id
    }
}

/// Coordinates Up/Down focus transitions between distinct horizontal rows on tvOS:
/// - Moving Left/Right inside a row or moving vertically inside a multi-row `LazyVGrid` is untouched.
/// - Crossing between rows redirects focus to the target row's currently selected item, or its leftmost item.
/// - If tvOS skips an intermediate narrow row (e.g. from a right-aligned header button), steps into that row instead.
/// - When `snapToFirstRowOnExternalEntry` is true, entering the pane from outside (sidebar Right,
///   TabBar Down, returning from a full-screen cover or a pushed detail page) restores the item
///   last focused in this pane if it is still focusable, otherwise falls back to the first visible
///   row's preferred item.
struct TVRowFocusCoordinator<Row: Hashable & Sendable>: ViewModifier {
    var focusBinding: FocusState<TVRowFocusItem<Row>?>.Binding
    let orderedRows: [Row]
    let isMultiRowGrid: @MainActor (Row) -> Bool
    let gridColumns: Int?
    let snapToFirstRowOnExternalEntry: Bool
    let preferredItem: @MainActor (Row) -> TVRowFocusItem<Row>?
    /// 判断「上次聚焦项」此刻是否仍可聚焦（例如按钮在加载中被 disabled）。
    /// 返回 false 时不再恢复该记忆，避免把 FocusState 写向禁用控件。
    let isItemFocusable: @MainActor (TVRowFocusItem<Row>) -> Bool

    @State private var activeRedirectTask: Task<Void, Never>?
    @State private var suppressedRedirectTarget: TVRowFocusItem<Row>?
    /// 上一次聚焦的行内项。全屏弹窗关闭等「从外部回到本面板」场景用它恢复原焦点，
    /// 而不是永远落回第一行的首选控件（例如从局域网助手返回后回到「局域网扫码助手」卡片）。
    @State private var lastFocusedItem: TVRowFocusItem<Row>?

    func body(content: Content) -> some View {
        content
            .onChange(of: focusBinding.wrappedValue) { oldValue, newValue in
                guard let newValue else {
                    activeRedirectTask?.cancel()
                    activeRedirectTask = nil
                    return
                }

                let previousFocusedItem = lastFocusedItem
                lastFocusedItem = newValue

                if suppressedRedirectTarget == newValue {
                    suppressedRedirectTarget = nil
                    return
                }

                // Same row (horizontal Left/Right or vertical travel within a single multi-row grid):
                // leave native tvOS Focus Engine handling intact.
                if let oldValue, oldValue.row == newValue.row {
                    activeRedirectTask?.cancel()
                    activeRedirectTask = nil
                    return
                }

                let targetRow: Row
                if let oldValue,
                   let oldIdx = orderedRows.firstIndex(of: oldValue.row),
                   let newIdx = orderedRows.firstIndex(of: newValue.row),
                   abs(newIdx - oldIdx) > 1 {
                    let step = newIdx > oldIdx ? 1 : -1
                    var candidateIdx = oldIdx + step
                    var resolvedRow = newValue.row
                    while candidateIdx != newIdx {
                        let candidate = orderedRows[candidateIdx]
                        if preferredItem(candidate) != nil {
                            resolvedRow = candidate
                            break
                        }
                        candidateIdx += step
                    }
                    targetRow = resolvedRow
                } else {
                    targetRow = newValue.row
                }

                // Returning Up from below into a multi-row grid should stay on the bottom row
                // rather than scrolling all the way back to the first item.
                if let oldValue,
                   let oldIdx = orderedRows.firstIndex(of: oldValue.row),
                   let targetIdx = orderedRows.firstIndex(of: targetRow),
                   oldIdx > targetIdx,
                   isMultiRowGrid(targetRow) {
                    return
                }

                // During a fast downward swipe into row 1+ of a multi-row grid, never pull focus back up to index 0.
                if let oldValue,
                   let oldIdx = orderedRows.firstIndex(of: oldValue.row),
                   let targetIdx = orderedRows.firstIndex(of: targetRow),
                   oldIdx < targetIdx,
                   targetRow == newValue.row,
                   isMultiRowGrid(targetRow),
                   let gridColumns,
                   newValue.index >= max(1, gridColumns) {
                    return
                }

                // Entering from outside the pane (TabBar Down, Settings sidebar Right, or
                // returning from a full-screen cover / pushed detail page): with
                // `snapToFirstRowOnExternalEntry`, restore the item last focused in this pane
                // (so dismissing a modal or popping a detail page returns to the control that
                // opened it, wherever it is) and fall back to the first visible row's preferred
                // item when the remembered item is gone or no longer focusable; otherwise keep
                // the previous landing-row-only snap.
                let preferred: TVRowFocusItem<Row>?
                if oldValue == nil {
                    guard let firstVisibleRow = orderedRows.first(where: { preferredItem($0) != nil }) else {
                        return
                    }
                    if snapToFirstRowOnExternalEntry {
                        if let previousFocusedItem,
                           orderedRows.contains(previousFocusedItem.row),
                           isItemFocusable(previousFocusedItem) {
                            preferred = previousFocusedItem
                        } else {
                            preferred = preferredItem(firstVisibleRow)
                        }
                    } else if targetRow == firstVisibleRow {
                        preferred = preferredItem(targetRow)
                    } else {
                        return
                    }
                } else {
                    preferred = preferredItem(targetRow)
                }

                guard let preferred, preferred != newValue else {
                    return
                }

                let expectedFocus = newValue
                activeRedirectTask?.cancel()
                activeRedirectTask = Task { @MainActor in
                    await Task.yield()
                    guard !Task.isCancelled, focusBinding.wrappedValue == expectedFocus else { return }
                    suppressedRedirectTarget = preferred
                    focusBinding.wrappedValue = preferred
                }
            }
    }
}

extension View {
    func tvFullWidthFocusSection(alignment: Alignment = .leading) -> some View {
        self
            .frame(maxWidth: .infinity, alignment: alignment)
            .focusSection()
    }

    func tvRowFocusNavigation<Row: Hashable & Sendable>(
        focus: FocusState<TVRowFocusItem<Row>?>.Binding,
        orderedRows: [Row],
        isMultiRowGrid: @escaping @MainActor (Row) -> Bool = { _ in false },
        gridColumns: Int? = nil,
        snapToFirstRowOnExternalEntry: Bool = false,
        isItemFocusable: @escaping @MainActor (TVRowFocusItem<Row>) -> Bool = { _ in true },
        preferredItem: @escaping @MainActor (Row) -> TVRowFocusItem<Row>?
    ) -> some View {
        modifier(
            TVRowFocusCoordinator(
                focusBinding: focus,
                orderedRows: orderedRows,
                isMultiRowGrid: isMultiRowGrid,
                gridColumns: gridColumns,
                snapToFirstRowOnExternalEntry: snapToFirstRowOnExternalEntry,
                preferredItem: preferredItem,
                isItemFocusable: isItemFocusable
            )
        )
    }
}

/// Focus-reactive button style for poster cards with scale-up and border highlight.
struct TVPosterCardButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    var cornerRadius: CGFloat = 16
    var focusScale: CGFloat = 1.07

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : (isFocused ? focusScale : 1.0))
            .shadow(
                color: isFocused ? .white.opacity(0.28) : .black.opacity(0.35),
                radius: isFocused ? 20 : 8,
                x: 0,
                y: isFocused ? 10 : 4
            )
            .focusEffectDisabled()
            .animation(.spring(response: 0.25, dampingFraction: 0.78), value: isFocused)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension View {
    /// Full-screen modal backdrop: blurred system material with a dark tint, matching tvOS sheet's dark glass look.
    func tvModalBackdrop() -> some View {
        background(
            ZStack {
                Rectangle()
                    .fill(.ultraThinMaterial)
                Color.black.opacity(0.45)
            }
            .ignoresSafeArea()
        )
    }
}

/// tvOS-style horizontal knob switch (capsule track + white circular knob), replacing text on/off pills.
struct TVKnobSwitch: View {
    @Binding var isOn: Bool
    var tint: Color = .blue
    var label: String = ""

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Color.clear
                .frame(width: 84, height: 48)
        }
        .buttonStyle(TVKnobSwitchStyle(isOn: isOn, tint: tint))
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(isOn ? "开启" : "关闭"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct TVKnobSwitchStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    let isOn: Bool
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Capsule()
                    .fill(isOn ? tint.opacity(0.9) : Color.white.opacity(isFocused ? 0.28 : 0.16))
            )
            .overlay(
                Capsule()
                    .strokeBorder(isFocused ? Color.white : Color.white.opacity(0.22), lineWidth: isFocused ? 3 : 1)
            )
            .overlay(alignment: isOn ? .leading : .trailing) {
                Circle()
                    .fill(Color.white)
                    .frame(width: 36, height: 36)
                    .padding(6)
                    .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
            }
            .scaleEffect(configuration.isPressed ? 0.94 : (isFocused ? 1.08 : 1.0))
            .shadow(color: isFocused ? Color.white.opacity(0.25) : .clear, radius: 12, y: 6)
            .focusEffectDisabled()
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isOn)
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isFocused)
    }
}

/// Focus-reactive pill button style for source switchers, category tags, and filter chips.
struct TVPillButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    var isSelected: Bool = false
    var tint: Color = .blue
    var horizontalPadding: CGFloat = 22
    var minWidth: CGFloat? = nil
    var minHeight: CGFloat = 62

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(isSelected ? .semibold : .medium))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: minWidth, minHeight: minHeight)
            .background(backgroundShape)
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: borderLineWidth)
            )
            .scaleEffect(configuration.isPressed ? 0.96 : (isFocused ? 1.06 : 1.0))
            .shadow(color: isFocused ? .white.opacity(0.22) : .clear, radius: 12, y: 6)
            .focusEffectDisabled()
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isFocused)
    }

    private var foregroundColor: Color {
        if isFocused {
            return .black
        }
        return isSelected ? .white : .primary
    }

    @ViewBuilder
    private var backgroundShape: some View {
        if isFocused {
            Capsule().fill(Color.white)
        } else if isSelected {
            Capsule().fill(tint.opacity(0.85))
        } else {
            Capsule().fill(Color.white.opacity(0.12))
        }
    }

    private var borderLineWidth: CGFloat {
        if isFocused {
            return isSelected ? 3.5 : 0
        }
        return 1
    }

    private var borderColor: Color {
        if isFocused {
            return isSelected ? tint : .clear
        }
        return isSelected ? tint : .white.opacity(0.18)
    }
}

/// Focus-reactive surface button style for chapter tiles, folder rows, and action cards.
struct TVSurfaceCardButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    var isSelected: Bool = false
    var isMuted: Bool = false
    var cornerRadius: CGFloat = 16
    var focusScale: CGFloat = 1.02

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isFocused ? Color.black : (isMuted ? Color.secondary : Color.primary))
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: isFocused ? 0 : 1)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : (isFocused ? focusScale : 1.0))
            .shadow(color: isFocused ? .white.opacity(0.24) : .clear, radius: 14, y: 6)
            .focusEffectDisabled()
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isFocused)
    }

    private var backgroundColor: Color {
        if isFocused {
            return .white
        }
        if isSelected {
            return Color.blue.opacity(0.32)
        }
        return Color.white.opacity(isMuted ? 0.06 : 0.11)
    }

    private var borderColor: Color {
        if isFocused {
            return .clear
        }
        return isSelected ? Color.blue : Color.white.opacity(0.14)
    }
}

/// Shared empty-state placeholder for tvOS views.
struct TVEmptyStateView: View {
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: systemImage)
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.title3.weight(.semibold))
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 680)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(TVPillButtonStyle(isSelected: true))
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(48)
    }
}

/// Shared error & retry block for tvOS views.
struct TVErrorRetryView: View {
    let message: String
    let retryTitle: String
    let onRetry: () -> Void
    var secondaryTitle: String? = nil
    var onSecondary: (() -> Void)? = nil

    init(
        message: String,
        retryTitle: String = "重试",
        onRetry: @escaping () -> Void,
        secondaryTitle: String? = nil,
        onSecondary: (() -> Void)? = nil
    ) {
        self.message = message
        self.retryTitle = retryTitle
        self.onRetry = onRetry
        self.secondaryTitle = secondaryTitle
        self.onSecondary = onSecondary
    }

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 52))
                .foregroundStyle(.orange)
            Text("加载失败")
                .font(.title3.weight(.semibold))
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 740)
            HStack(spacing: 20) {
                Button(retryTitle, action: onRetry)
                    .buttonStyle(TVPillButtonStyle(isSelected: true))
                if let secondaryTitle, let onSecondary {
                    Button(secondaryTitle, action: onSecondary)
                        .buttonStyle(TVPillButtonStyle())
                }
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(48)
    }
}

/// Shared onboarding view displayed when no `.js` comic sources are installed/enabled yet.
struct TVNoSourcesOnboardingView: View {
    let appViewModel: AppViewModel

    var body: some View {
        TVEmptyStateView(
            systemImage: "puzzlepiece.extension",
            title: "暂无可用漫画源",
            message: "请通过「局域网扫码上传」从手机浏览器导入 Venera .js 漫画源文件，或前往「设置 → 漫画源管理」通过 URL 导入并启用。",
            actionTitle: "打开局域网扫码传源"
        ) {
            Task {
                await appViewModel.presentLANCompanion()
            }
        }
    }
}

/// Shared modal sheet allowing tvOS D-pad reordering of comic sources across Discover, Search, Bookshelf, and Settings.
struct SourceOrderSheet: View {
    let appViewModel: AppViewModel
    let title: String
    let sources: [ComicSourceDescriptor]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 18) {
                    Text(title)
                        .font(.title2.weight(.bold))
                    Spacer()
                    Button("完成") {
                        dismiss()
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: true))
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .padding(.top, 44)
                .focusSection()

                ScrollView {
                    LazyVStack(spacing: 14) {
                        let subsetKeys = sources.map(\.key)
                        ForEach(Array(sources.enumerated()), id: \.element.key) { index, source in
                            HStack(spacing: 16) {
                                Text("\(index + 1).")
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, alignment: .leading)

                                Text(source.name)
                                    .font(.headline)
                                    .lineLimit(1)

                                Spacer()

                                Button {
                                    Task { await appViewModel.moveSourceToFirst(key: source.key) }
                                } label: {
                                    Label("置顶", systemImage: "arrow.up.to.line")
                                }
                                .buttonStyle(TVPillButtonStyle())
                                .disabled(index == 0)

                                Button {
                                    Task {
                                        await appViewModel.moveSource(
                                            key: source.key,
                                            step: -1,
                                            withinSubsetKeys: subsetKeys
                                        )
                                    }
                                } label: {
                                    Label("上移", systemImage: "chevron.up")
                                }
                                .buttonStyle(TVPillButtonStyle())
                                .disabled(index == 0)

                                Button {
                                    Task {
                                        await appViewModel.moveSource(
                                            key: source.key,
                                            step: 1,
                                            withinSubsetKeys: subsetKeys
                                        )
                                    }
                                } label: {
                                    Label("下移", systemImage: "chevron.down")
                                }
                                .buttonStyle(TVPillButtonStyle())
                                .disabled(index == sources.count - 1)
                            }
                            .padding(.horizontal, 24)
                            .padding(.vertical, 16)
                            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .focusSection()
                        }
                    }
                    .padding(.horizontal, TVLayout.horizontalPadding)
                    .padding(.bottom, 60)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

#if canImport(UIKit)
import UIKit

/// tvOS text field backed by `UITextField`, using UIKit's official alignment properties
/// (`contentVerticalAlignment = .center` and `textAlignment`) while syncing SwiftUI focus state.
struct TVAlignedTextField<FocusID: Hashable>: View {
    let placeholder: String
    @Binding var text: String
    var isSecure: Bool = false
    var centered: Bool = false
    let focusBinding: FocusState<FocusID?>.Binding
    let focusID: FocusID
    var onEditingEnded: (() -> Void)? = nil

    var body: some View {
        TVAlignedTextFieldRepresentable(
            placeholder: placeholder,
            text: $text,
            isSecure: isSecure,
            centered: centered,
            isTargetFocus: focusBinding.wrappedValue == focusID,
            onFocusChanged: { focused in
                if focused, focusBinding.wrappedValue != focusID {
                    focusBinding.wrappedValue = focusID
                }
            },
            onEditingEnded: onEditingEnded
        )
    }
}

private struct TVAlignedTextFieldRepresentable: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let isSecure: Bool
    let centered: Bool
    let isTargetFocus: Bool
    let onFocusChanged: (Bool) -> Void
    let onEditingEnded: (() -> Void)?

    final class Coordinator {
        var wasTargetFocus = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> TVAlignedUITextField {
        let field = TVAlignedUITextField()
        apply(to: field)
        field.text = text
        return field
    }

    func updateUIView(_ uiView: TVAlignedUITextField, context: Context) {
        apply(to: uiView)
        if uiView.text != text {
            uiView.text = text
        }
        if isTargetFocus && !context.coordinator.wasTargetFocus && !uiView.isFocused {
            uiView.requestFocus()
        }
        context.coordinator.wasTargetFocus = isTargetFocus
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TVAlignedUITextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 400, height: 62)
    }

    private func apply(to field: TVAlignedUITextField) {
        field.onTextChange = { newText in
            if text != newText {
                text = newText
            }
        }
        field.onFocusChanged = onFocusChanged
        field.onEditingEnded = onEditingEnded
        field.configure(
            placeholder: placeholder,
            isSecure: isSecure,
            centered: centered
        )
    }
}

@MainActor
private final class TVAlignedUITextField: UITextField {
    var onTextChange: ((String) -> Void)?
    var onFocusChanged: ((Bool) -> Void)?
    var onEditingEnded: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        contentVerticalAlignment = .center
        textColor = .white
        tintColor = .white
        font = UIFont.preferredFont(forTextStyle: .callout)
        backgroundColor = UIColor.white.withAlphaComponent(0.12)
        borderStyle = .none
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        autocorrectionType = .no
        autocapitalizationType = .none

        let leadingSpacer = UIView(frame: CGRect(x: 0, y: 0, width: 22, height: 1))
        let trailingSpacer = UIView(frame: CGRect(x: 0, y: 0, width: 22, height: 1))
        leftView = leadingSpacer
        leftViewMode = .always
        rightView = trailingSpacer
        rightViewMode = .always

        addTarget(self, action: #selector(handleEditingChanged), for: .editingChanged)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleEditingEnded),
            name: UITextField.textDidEndEditingNotification,
            object: self
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(placeholder: String, isSecure: Bool, centered: Bool) {
        attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.45)]
        )
        isSecureTextEntry = isSecure
        textAlignment = centered ? .center : .left
    }

    @objc private func handleEditingChanged() {
        onTextChange?(text ?? "")
    }

    @objc private func handleEditingEnded() {
        onEditingEnded?()
    }

    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = isFocused
        coordinator.addCoordinatedAnimations({
            self.updateFocusChrome(focused: focused)
        }, completion: nil)
        Task { @MainActor [weak self] in
            self?.onFocusChanged?(focused)
        }
    }

    private func updateFocusChrome(focused: Bool) {
        layer.borderWidth = focused ? 3 : 0
        layer.borderColor = UIColor.white.cgColor
        transform = focused ? CGAffineTransform(scaleX: 1.02, y: 1.02) : .identity
    }

    func requestFocus() {
        guard window != nil else { return }
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.window != nil else { return }
            UIFocusSystem.focusSystem(for: self)?.requestFocusUpdate(to: self)
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
        }
    }
}
#endif
