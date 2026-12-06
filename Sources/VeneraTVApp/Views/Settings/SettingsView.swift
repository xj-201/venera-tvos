import SwiftUI
import VeneraCore

/// Navigation routes inside the Settings tab.
enum SettingsRoute: Hashable {
    case sourceManagement
    case sourceDetail(sourceKey: String)
}

private enum SettingsFocusRow: Hashable, CaseIterable {
    case sourcesAndCompanion
    case listColumns
    case listSourceSelector
    case listFieldsGrid
    case listReset
    case readingMode
    case scrollDirection
    case webtoonStep
    case jogWheel
    case cacheActions
    case cacheAutoToggle
    case cachePresets
    case cacheRetentionPresets
    case helperCaptionsToggle
}

/// Tab 5: Settings screen for source management, LAN QR companion, reading defaults,
/// and online image cache limits/clearing.
/// Intentionally omits proxy/DNS settings, WebDAV sync, and offline downloads.
struct SettingsView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SettingsViewModel

    @State private var navPath: [SettingsRoute] = []
    @State private var isClearCacheAlertPresented = false
    @State private var selectedDisplaySourceKey: String? = nil
    @AppStorage(ReaderPreferenceKeys.arcTimelinePreviewEnabled) private var isArcTimelinePreviewEnabled = false
    private typealias SettingsFocusID = TVRowFocusItem<SettingsFocusRow>
    @FocusState private var focusedItem: SettingsFocusID?

    var body: some View {
        NavigationStack(path: $navPath) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 36) {
                    if let status = viewModel.statusMessage, !status.isEmpty {
                        bannerView(message: status, tint: .green, systemImage: "checkmark.circle.fill")
                    }
                    if let error = viewModel.errorMessage, !error.isEmpty {
                        bannerView(message: error, tint: .orange, systemImage: "exclamationmark.triangle.fill")
                    }

                    sourcesAndCompanionSection
                    listDisplaySection
                    readingDefaultsSection
                    cacheManagementSection
                    helperCaptionsSection
                    aboutSection
                }
                .padding(.vertical, TVLayout.verticalPadding)
                .padding(.horizontal, TVLayout.horizontalPadding)
            }
            .toolbar(.hidden, for: .navigationBar)
            .tvRowFocusNavigation(
                focus: $focusedItem,
                orderedRows: SettingsFocusRow.allCases,
                isMultiRowGrid: { $0 == .listFieldsGrid },
                preferredItem: preferredFocusItem(for:)
            )
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .sourceManagement:
                    SourceManagementView(
                        appViewModel: appViewModel,
                        viewModel: viewModel,
                        onOpenSourceDetail: { key in
                            navPath.append(.sourceDetail(sourceKey: key))
                        }
                    )
                case .sourceDetail(let sourceKey):
                    if let source = viewModel.sources.first(where: { $0.key == sourceKey }) {
                        SourceDetailSettingsView(
                            appViewModel: appViewModel,
                            viewModel: viewModel,
                            source: source
                        )
                    } else {
                        TVEmptyStateView(
                            systemImage: "puzzlepiece.extension",
                            title: "漫画源不存在",
                            message: "该漫画源可能已被移除。"
                        )
                    }
                }
            }
            .task {
                await viewModel.refreshCacheUsage()
            }
            .onChange(of: viewModel.sources.map(\.key)) { _, keys in
                if let selected = selectedDisplaySourceKey, !keys.contains(selected) {
                    selectedDisplaySourceKey = nil
                }
            }
            .alert("确认清理在线图片缓存？", isPresented: $isClearCacheAlertPresented) {
                Button("取消", role: .cancel) {}
                Button("清理", role: .destructive) {
                    Task { await viewModel.clearImageCache() }
                }
            } message: {
                Text("将清空内存中及 Caches 目录的临时图片缓存，不影响漫画源与阅读历史。")
            }
        }
    }

    private var sourcesAndCompanionSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("漫画源与局域网助手")
                .font(.title3.weight(.bold))

            HStack(spacing: 24) {
                Button {
                    navPath.append(.sourceManagement)
                } label: {
                    HStack(spacing: 16) {
                        Image(systemName: "puzzlepiece.extension.fill")
                            .font(.title2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("漫画源管理")
                                .font(.headline)
                            let enabledCount = viewModel.sources.filter(\.isEnabled).count
                            Text("已安装 \(viewModel.sources.count) 个源 · 已启用 \(enabledCount) 个")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .padding(24)
                }
                .buttonStyle(TVSurfaceCardButtonStyle())
                .focused($focusedItem, equals: SettingsFocusID(row: .sourcesAndCompanion, index: 0, id: "sources"))

                Button {
                    Task { await appViewModel.presentLANCompanion() }
                } label: {
                    HStack(spacing: 16) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.title2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("局域网扫码助手")
                                .font(.headline)
                            if viewModel.showHelperCaptions {
                                Text("手机扫码导入 Cookie/Session 或上传 .js 漫画源")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .padding(24)
                }
                .buttonStyle(TVSurfaceCardButtonStyle())
                .focused($focusedItem, equals: SettingsFocusID(row: .sourcesAndCompanion, index: 1, id: "lan"))
            }
            .tvFullWidthFocusSection()
        }
    }

    private var listDisplaySection: some View {
        let fieldColumns = Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: 3)
        let supportedFields = viewModel.supportedListDisplayFields(for: selectedDisplaySourceKey)
        let activeFields = viewModel.listDisplayFields(for: selectedDisplaySourceKey)

        return VStack(alignment: .leading, spacing: 18) {
            Text("列表与卡片展示")
                .font(.title3.weight(.bold))

            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 16) {
                    Text("每行显示漫画数量：\(viewModel.listColumnsPerRow) 本")
                        .font(.headline)

                    Button("-") {
                        let next = viewModel.listColumnsPerRow - 1
                        viewModel.setListColumnsPerRow(next)
                        if viewModel.listColumnsPerRow <= ComicListDisplayPreferences.allowedColumnsRange.lowerBound {
                            focusedItem = SettingsFocusID(row: .listColumns, index: 1, id: "cols-plus")
                        }
                    }
                    .buttonStyle(TVPillButtonStyle())
                    .focused($focusedItem, equals: SettingsFocusID(row: .listColumns, index: 0, id: "cols-minus"))
                    .disabled(viewModel.listColumnsPerRow <= ComicListDisplayPreferences.allowedColumnsRange.lowerBound)

                    Button("+") {
                        let next = viewModel.listColumnsPerRow + 1
                        viewModel.setListColumnsPerRow(next)
                        if viewModel.listColumnsPerRow >= ComicListDisplayPreferences.allowedColumnsRange.upperBound {
                            focusedItem = SettingsFocusID(row: .listColumns, index: 0, id: "cols-minus")
                        }
                    }
                    .buttonStyle(TVPillButtonStyle())
                    .focused($focusedItem, equals: SettingsFocusID(row: .listColumns, index: 1, id: "cols-plus"))
                    .disabled(viewModel.listColumnsPerRow >= ComicListDisplayPreferences.allowedColumnsRange.upperBound)

                    Spacer()
                }
                .tvFullWidthFocusSection()

                listSourceSelectorView

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("卡片标题下方展示字段（最多选择 \(ComicListDisplayPreferences.maxSelectedFields) 项，已选 \(activeFields.count)/\(ComicListDisplayPreferences.maxSelectedFields)）")
                            .font(.headline)
                        Spacer()
                    }

                    if viewModel.showHelperCaptions {
                        Text("「列表直出」零额外请求；带有「需额外加载详情 / 可能触发风控」的字段会逐卡请求详情接口（拷贝/热辣漫画已自动跳过后台补全）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    LazyVGrid(columns: fieldColumns, spacing: 18) {
                        let fields = Array(supportedFields.enumerated())
                        ForEach(fields, id: \.element.id) { idx, field in
                            listDisplayFieldCard(idx: idx, field: field, activeFields: activeFields)
                        }
                    }
                }
                .tvFullWidthFocusSection()

                listResetRow
            }
            .padding(28)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private var listSourceSelectorView: some View {
        let selectedSourceName: String? = selectedDisplaySourceKey.flatMap { key in
            viewModel.sources.first(where: { $0.key == key })?.name ?? key
        }
        let hasCustomSelected: Bool = {
            guard let key = selectedDisplaySourceKey else { return false }
            return viewModel.hasCustomListDisplayFields(for: key)
        }()

        return VStack(alignment: .leading, spacing: 12) {
            Text("按漫画源定制展示字段")
                .font(.headline)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        let globalItem = SettingsFocusID(row: .listSourceSelector, index: 0, id: "__global__")
                        Button("全局") {
                            selectedDisplaySourceKey = nil
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: selectedDisplaySourceKey == nil, tint: .teal))
                        .focused($focusedItem, equals: globalItem)
                        .id(globalItem)

                        ForEach(Array(viewModel.sources.enumerated()), id: \.element.key) { idx, source in
                            let isCustomized = viewModel.hasCustomListDisplayFields(for: source.key)
                            let isSelected = selectedDisplaySourceKey == source.key
                            let item = SettingsFocusID(row: .listSourceSelector, index: idx + 1, id: "src-\(source.key)")

                            Button {
                                selectedDisplaySourceKey = source.key
                            } label: {
                                if isCustomized {
                                    Label(source.name, systemImage: "checkmark.circle.fill")
                                } else {
                                    Text(source.name)
                                }
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: isSelected, tint: isCustomized ? .indigo : .blue))
                            .focused($focusedItem, equals: item)
                            .id(item)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onChange(of: focusedItem) { _, newValue in
                    if let newValue, newValue.row == .listSourceSelector {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(newValue, anchor: newValue.index == 0 ? .leading : .center)
                        }
                    }
                }
            }

            if viewModel.showHelperCaptions {
                if let selectedSourceName {
                    Text(hasCustomSelected
                        ? "当前编辑：「\(selectedSourceName)」专属字段配置（已覆盖全局）"
                        : "当前编辑：「\(selectedSourceName)」· 尚未定制，当前沿用全局；点选下方字段即可为其单独保存")
                        .font(.caption)
                        .foregroundStyle(hasCustomSelected ? .teal : .secondary)
                } else {
                    Text("当前编辑：全局（未单独定制的漫画源将沿用此配置）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .tvFullWidthFocusSection()
    }

    private var listResetRow: some View {
        let customSourceKey: String? = {
            guard let key = selectedDisplaySourceKey,
                  viewModel.hasCustomListDisplayFields(for: key) else {
                return nil
            }
            return key
        }()
        let customSourceName: String = customSourceKey.flatMap { key in
            viewModel.sources.first(where: { $0.key == key })?.name ?? key
        } ?? ""

        return HStack(spacing: 16) {
            if let customSourceKey {
                Button {
                    viewModel.resetListDisplayFields(for: customSourceKey)
                    focusedItem = SettingsFocusID(row: .listReset, index: 0, id: "list-reset")
                } label: {
                    Label("清除「\(customSourceName)」定制（跟随全局）", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(TVPillButtonStyle(tint: .orange))
                .focused($focusedItem, equals: SettingsFocusID(row: .listReset, index: 0, id: "list-reset-source"))
            }

            Button {
                viewModel.resetListDisplayDefaults()
            } label: {
                Label("恢复全局默认（5 本 / 行 · 副标题 + 标签）", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(TVPillButtonStyle())
            .focused($focusedItem, equals: SettingsFocusID(
                row: .listReset,
                index: customSourceKey == nil ? 0 : 1,
                id: "list-reset"
            ))

            Spacer()
        }
        .tvFullWidthFocusSection()
    }

    private func listDisplayFieldCard(
        idx: Int,
        field: ComicListDisplayField,
        activeFields: [ComicListDisplayField]
    ) -> some View {
        let selectedIndex = activeFields.firstIndex(of: field)
        let isSelected = selectedIndex != nil
        let focusItem = SettingsFocusID(row: .listFieldsGrid, index: idx, id: field.rawValue)

        return Button {
            let changed = viewModel.toggleListDisplayField(field, for: selectedDisplaySourceKey)
            if !changed {
                appViewModel.showToast("最多只能选择 \(ComicListDisplayPreferences.maxSelectedFields) 个卡片展示字段")
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(field.displayName)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    if let order = selectedIndex {
                        Label("#\(order + 1)", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                }

                HStack(spacing: 6) {
                    Text(field.costBadgeText)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (field.isZeroCostListField ? Color.teal : Color.orange).opacity(0.88),
                            in: Capsule()
                        )

                    if let riskText = field.riskBadgeText {
                        Text(riskText)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.red.opacity(0.85), in: Capsule())
                    }
                }

                Text(field.summaryDescription)
                    .font(.caption2)
                    .opacity(0.8)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 132, maxHeight: 132, alignment: .topLeading)
        }
        .buttonStyle(TVSurfaceCardButtonStyle(isSelected: isSelected))
        .focused($focusedItem, equals: focusItem)
    }

    private var readingDefaultsSection: some View {
        let singleModeLabel = ReadingMode.singlePage(rightToLeft: viewModel.defaultReadingMode.isRightToLeft).compactArrowLabel
        let doubleModeLabel = ReadingMode.doublePage(rightToLeft: viewModel.defaultReadingMode.isRightToLeft).compactArrowLabel

        return VStack(alignment: .leading, spacing: 22) {
            Text("阅读默认设置")
                .font(.title3.weight(.bold))

            VStack(alignment: .leading, spacing: 14) {
                Text("默认阅读模式")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                HStack(spacing: 16) {
                    Button(singleModeLabel) {
                        viewModel.setDefaultReadingMode(viewModel.defaultReadingMode.togglingSinglePage())
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: viewModel.defaultReadingMode.isSinglePage))
                    .focused($focusedItem, equals: SettingsFocusID(row: .readingMode, index: 0, id: "single-page"))

                    Button(doubleModeLabel) {
                        viewModel.setDefaultReadingMode(viewModel.defaultReadingMode.togglingDoublePage())
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: viewModel.defaultReadingMode.isDoublePage))
                    .focused($focusedItem, equals: SettingsFocusID(row: .readingMode, index: 1, id: "double-page"))

                    Button(ReadingMode.webtoon.displayName) {
                        viewModel.setDefaultReadingMode(.webtoon)
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: viewModel.defaultReadingMode == .webtoon))
                    .focused($focusedItem, equals: SettingsFocusID(row: .readingMode, index: 2, id: "webtoon"))

                    Spacer()
                }
                .tvFullWidthFocusSection()
            }

            VStack(alignment: .leading, spacing: 14) {
                Text("触控板滚动方向")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                HStack(spacing: 16) {
                    ForEach(Array(ScrollDirectionMode.allCases.enumerated()), id: \.element) { idx, direction in
                        Button(direction.displayName) {
                            viewModel.setScrollDirection(direction)
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: viewModel.scrollDirection == direction, tint: .indigo))
                        .focused($focusedItem, equals: SettingsFocusID(row: .scrollDirection, index: idx, id: direction.rawValue))
                    }
                }
                .tvFullWidthFocusSection()
            }

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 16) {
                    Text("条漫默认图片宽度（30%–100%）：\(Int((viewModel.webtoonWidthRatio * 100).rounded()))%")
                        .font(.headline)
                        .foregroundStyle(.secondary)

                    Button("-5%") {
                        viewModel.setWebtoonWidthRatio(viewModel.webtoonWidthRatio - 0.05)
                        if viewModel.webtoonWidthRatio <= 0.301 {
                            focusedItem = SettingsFocusID(row: .webtoonStep, index: 1, id: "plus")
                        }
                    }
                    .buttonStyle(TVPillButtonStyle(tint: .orange))
                    .focused($focusedItem, equals: SettingsFocusID(row: .webtoonStep, index: 0, id: "minus"))
                    .disabled(viewModel.webtoonWidthRatio <= 0.301)

                    Button("+5%") {
                        viewModel.setWebtoonWidthRatio(viewModel.webtoonWidthRatio + 0.05)
                        if viewModel.webtoonWidthRatio >= 0.999 {
                            focusedItem = SettingsFocusID(row: .webtoonStep, index: 0, id: "minus")
                        }
                    }
                    .buttonStyle(TVPillButtonStyle(tint: .orange))
                    .focused($focusedItem, equals: SettingsFocusID(row: .webtoonStep, index: 1, id: "plus"))
                    .disabled(viewModel.webtoonWidthRatio >= 0.999)
                }
                .tvFullWidthFocusSection()
            }

            VStack(alignment: .leading, spacing: 14) {
                Text("遥控器圆环时间线微调")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                HStack(spacing: 16) {
                    Button {
                        viewModel.setJogWheelEnabled(!viewModel.isJogWheelEnabled)
                    } label: {
                        Label(
                            viewModel.isJogWheelEnabled ? "已开启：沿圆环顺/逆时针画圈微调跳转" : "已关闭圆环手势",
                            systemImage: viewModel.isJogWheelEnabled ? "dial.medium.fill" : "dial.medium"
                        )
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: viewModel.isJogWheelEnabled, tint: .mint))
                    .focused($focusedItem, equals: SettingsFocusID(row: .jogWheel, index: 0, id: "jog"))

                    Button {
                        isArcTimelinePreviewEnabled.toggle()
                    } label: {
                        Label(
                            isArcTimelinePreviewEnabled ? "预览开关：开启" : "预览开关：关闭",
                            systemImage: isArcTimelinePreviewEnabled ? "rectangle.stack.fill" : "rectangle.stack"
                        )
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: isArcTimelinePreviewEnabled, tint: .teal))
                    .focused($focusedItem, equals: SettingsFocusID(row: .jogWheel, index: 1, id: "arc-preview"))

                    Spacer()
                }
                .tvFullWidthFocusSection()
            }
        }
    }

    private var cacheManagementSection: some View {
        let sizePresets = SettingsViewModel.allowedCacheMaxSizeMBPresets
        let agePresets = SettingsViewModel.allowedCacheMaxAgeDaysPresets

        return VStack(alignment: .leading, spacing: 18) {
            Text("在线图片缓存与自动清理")
                .font(.title3.weight(.bold))

            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("当前缓存占用：\(viewModel.formattedCacheUsage)")
                            .font(.headline)
                        if viewModel.showHelperCaptions {
                            let cleanupSuffix = viewModel.formattedLastCacheCleanup.map { " · 上次清理 \($0)" } ?? ""
                            Text("策略：\(viewModel.autoClearCacheEnabled ? "自动清理已开启" : "仅手动清理") · 上限 \(viewModel.maxCacheSizeMB) MB · 保留 \(viewModel.cacheMaxAgeDays) 天\(cleanupSuffix)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    Button {
                        Task { await viewModel.refreshCacheUsage() }
                    } label: {
                        Label("刷新统计", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(TVPillButtonStyle())
                    .focused($focusedItem, equals: SettingsFocusID(row: .cacheActions, index: 0, id: "refresh-cache"))

                    Button(role: .destructive) {
                        isClearCacheAlertPresented = true
                    } label: {
                        Label("清空全部缓存", systemImage: "trash")
                    }
                    .buttonStyle(TVPillButtonStyle(tint: .red))
                    .focused($focusedItem, equals: SettingsFocusID(row: .cacheActions, index: 1, id: "clear-cache"))
                }
                .tvFullWidthFocusSection()

                HStack(spacing: 16) {
                    Text("自动清除缓存：")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    Button {
                        Task {
                            await viewModel.setAutoClearCacheEnabled(!viewModel.autoClearCacheEnabled)
                        }
                    } label: {
                        Label(
                            viewModel.autoClearCacheEnabled ? "已开启" : "已关闭",
                            systemImage: viewModel.autoClearCacheEnabled ? "checkmark.circle.fill" : "pause.circle"
                        )
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: viewModel.autoClearCacheEnabled, tint: .green))
                    .focused($focusedItem, equals: SettingsFocusID(row: .cacheAutoToggle, index: 0, id: "auto-clear-toggle"))

                    Spacer()
                }
                .tvFullWidthFocusSection()

                HStack(spacing: 16) {
                    Text("磁盘上限：")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    ForEach(Array(sizePresets.enumerated()), id: \.element) { idx, mb in
                        Button("\(mb) MB") {
                            Task { await viewModel.setMaxCacheSizeMB(mb) }
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: viewModel.maxCacheSizeMB == mb))
                        .focused($focusedItem, equals: SettingsFocusID(row: .cachePresets, index: idx, id: "\(mb)"))
                    }
                }
                .tvFullWidthFocusSection()

                HStack(spacing: 16) {
                    Text("过期保留：")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    ForEach(Array(agePresets.enumerated()), id: \.element) { idx, days in
                        Button("\(days) 天") {
                            Task { await viewModel.setCacheMaxAgeDays(days) }
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: viewModel.cacheMaxAgeDays == days, tint: .indigo))
                        .focused($focusedItem, equals: SettingsFocusID(row: .cacheRetentionPresets, index: idx, id: "\(days)"))
                    }
                }
                .tvFullWidthFocusSection()
            }
            .padding(28)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private var helperCaptionsSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("界面提示说明")
                .font(.title3.weight(.bold))

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 16) {
                    Button {
                        viewModel.setShowHelperCaptions(!viewModel.showHelperCaptions)
                    } label: {
                        Label(
                            viewModel.showHelperCaptions ? "小字提示说明开关：已开启" : "小字提示说明开关：已关闭",
                            systemImage: viewModel.showHelperCaptions ? "text.bubble.fill" : "text.bubble"
                        )
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: viewModel.showHelperCaptions, tint: .teal))
                    .focused($focusedItem, equals: SettingsFocusID(row: .helperCaptionsToggle, index: 0, id: "helper-captions"))

                    Spacer()
                }
                .tvFullWidthFocusSection()

                if viewModel.showHelperCaptions {
                    Text("关闭后将隐藏各页面用于操作引导的辅助小字说明，仅保留标题、计数与核心操作提示。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(28)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("关于 Venera tvOS")
                .font(.title3.weight(.bold))

            VStack(alignment: .leading, spacing: 8) {
                Text("Venera tvOS 纯在线漫画阅读器")
                    .font(.headline)
                Text("原生复用 Venera .js 漫画源与 assets/init.js 运行时；专注大屏在线浏览、聚合搜索、源内账号书架、评论互动与 4K 在线阅读。网络请求使用系统路由网络。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private func bannerView(message: String, tint: Color, systemImage: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            Text(message)
                .font(.callout)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
    }

    private func preferredFocusItem(for row: SettingsFocusRow) -> SettingsFocusID? {
        switch row {
        case .sourcesAndCompanion:
            return SettingsFocusID(row: .sourcesAndCompanion, index: 0, id: "sources")
        case .listColumns:
            if viewModel.listColumnsPerRow > ComicListDisplayPreferences.allowedColumnsRange.lowerBound {
                return SettingsFocusID(row: .listColumns, index: 0, id: "cols-minus")
            }
            return SettingsFocusID(row: .listColumns, index: 1, id: "cols-plus")
        case .listSourceSelector:
            if let selectedKey = selectedDisplaySourceKey,
               let idx = viewModel.sources.firstIndex(where: { $0.key == selectedKey }) {
                return SettingsFocusID(row: .listSourceSelector, index: idx + 1, id: "src-\(selectedKey)")
            }
            return SettingsFocusID(row: .listSourceSelector, index: 0, id: "__global__")
        case .listFieldsGrid:
            let supportedFields = viewModel.supportedListDisplayFields(for: selectedDisplaySourceKey)
            guard !supportedFields.isEmpty else { return nil }
            let activeFields = viewModel.listDisplayFields(for: selectedDisplaySourceKey)
            if let selected = activeFields.first,
               let idx = supportedFields.firstIndex(of: selected) {
                return SettingsFocusID(row: .listFieldsGrid, index: idx, id: selected.rawValue)
            }
            return SettingsFocusID(row: .listFieldsGrid, index: 0, id: supportedFields[0].rawValue)
        case .listReset:
            if let selectedKey = selectedDisplaySourceKey,
               viewModel.hasCustomListDisplayFields(for: selectedKey) {
                return SettingsFocusID(row: .listReset, index: 0, id: "list-reset-source")
            }
            return SettingsFocusID(row: .listReset, index: 0, id: "list-reset")
        case .readingMode:
            if viewModel.defaultReadingMode.isSinglePage {
                return SettingsFocusID(row: .readingMode, index: 0, id: "single-page")
            }
            if viewModel.defaultReadingMode.isDoublePage {
                return SettingsFocusID(row: .readingMode, index: 1, id: "double-page")
            }
            return SettingsFocusID(row: .readingMode, index: 2, id: "webtoon")
        case .scrollDirection:
            let dirs = ScrollDirectionMode.allCases
            if let idx = dirs.firstIndex(of: viewModel.scrollDirection) {
                return SettingsFocusID(row: .scrollDirection, index: idx, id: dirs[idx].rawValue)
            }
            return SettingsFocusID(row: .scrollDirection, index: 0, id: dirs[0].rawValue)
        case .webtoonStep:
            if viewModel.webtoonWidthRatio > 0.301 {
                return SettingsFocusID(row: .webtoonStep, index: 0, id: "minus")
            }
            return SettingsFocusID(row: .webtoonStep, index: 1, id: "plus")
        case .jogWheel:
            return SettingsFocusID(row: .jogWheel, index: 0, id: "jog")
        case .cacheActions:
            return SettingsFocusID(row: .cacheActions, index: 0, id: "refresh-cache")
        case .cacheAutoToggle:
            return SettingsFocusID(row: .cacheAutoToggle, index: 0, id: "auto-clear-toggle")
        case .cachePresets:
            let sizePresets = SettingsViewModel.allowedCacheMaxSizeMBPresets
            if let idx = sizePresets.firstIndex(of: viewModel.maxCacheSizeMB) {
                return SettingsFocusID(row: .cachePresets, index: idx, id: "\(sizePresets[idx])")
            }
            return SettingsFocusID(row: .cachePresets, index: 0, id: "\(sizePresets[0])")
        case .cacheRetentionPresets:
            let agePresets = SettingsViewModel.allowedCacheMaxAgeDaysPresets
            if let idx = agePresets.firstIndex(of: viewModel.cacheMaxAgeDays) {
                return SettingsFocusID(row: .cacheRetentionPresets, index: idx, id: "\(agePresets[idx])")
            }
            return SettingsFocusID(row: .cacheRetentionPresets, index: 0, id: "\(agePresets[0])")
        case .helperCaptionsToggle:
            return SettingsFocusID(row: .helperCaptionsToggle, index: 0, id: "helper-captions")
        }
    }
}
