import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import VeneraCore

/// Navigation routes inside the Settings tab.
enum SettingsRoute: Hashable {
    case sourceManagement
    case sourceDetail(sourceKey: String)
}

private enum SettingsSidebarCategory: String, CaseIterable, Identifiable, Hashable {
    case sources
    case listAppearance
    case reading
    case cache
    case proxy
    case helperCaptions
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sources: return "漫画源"
        case .listAppearance: return "列表外观"
        case .reading: return "阅读设置"
        case .cache: return "缓存管理"
        case .proxy: return "代理设置"
        case .helperCaptions: return "说明显示"
        case .about: return "关于"
        }
    }

    var systemImage: String {
        switch self {
        case .sources: return "puzzlepiece.extension.fill"
        case .listAppearance: return "rectangle.grid.2x2.fill"
        case .reading: return "book.pages.fill"
        case .cache: return "internaldrive.fill"
        case .proxy: return "network"
        case .helperCaptions: return "text.bubble.fill"
        case .about: return "info.circle.fill"
        }
    }
}

private enum SettingsFocusRow: Hashable {
    case sourcesAndCompanion
    case proxyToggle
    case proxyType
    case proxyAuth
    case sourceProxyPolicy(Int)
    case listColumns
    case listSourceSelector
    case listReset
    case listFieldsGrid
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

/// Tab 5: Left-sidebar split-pane Settings screen for source management, LAN QR companion,
/// app-level proxy configuration, list appearance customization, reading defaults, cache management pie chart,
/// helper caption control, and about info.
struct SettingsView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SettingsViewModel

    @State private var navPath: [SettingsRoute] = []
    @State private var selectedCategory: SettingsSidebarCategory = .sources
    @State private var isClearCacheAlertPresented = false
    @State private var selectedDisplaySourceKey: String? = nil
    @State private var proxyHostInput = ""
    @State private var proxyPortInput = "7890"
    @State private var proxyUsernameInput = ""
    @State private var proxyPasswordInput = ""
    @AppStorage(ReaderPreferenceKeys.arcTimelinePreviewEnabled) private var isArcTimelinePreviewEnabled = false
    @AppStorage(ReaderPreferenceKeys.pagedDirection) private var storedPagedDirectionRaw = ""

    @Namespace private var sidebarFocusScope
    private typealias SettingsFocusID = TVRowFocusItem<SettingsFocusRow>
    @FocusState private var focusedSidebarCategory: SettingsSidebarCategory?
    @FocusState private var focusedItem: SettingsFocusID?

    private var enabledSources: [ComicSourceDescriptor] {
        viewModel.sources.filter(\.isEnabled)
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            HStack(alignment: .top, spacing: 44) {
                sidebarNavigation
                    .frame(width: 360)
                    .padding(.top, 43)
                    .focusSection()
                    .focusScope(sidebarFocusScope)

                rightDetailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .focusSection()
            }
            .padding(.top, 28)
            .padding(.horizontal, TVLayout.horizontalPadding)
            .padding(.bottom, TVLayout.verticalPadding)
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: navPath) { _, newPath in
                if !newPath.contains(.sourceManagement) {
                    viewModel.indexEntries = []
                }
            }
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
                syncProxyDraftFromViewModel()
                await viewModel.refreshCacheUsage()
            }
            .onChange(of: focusedSidebarCategory) { _, newCategory in
                guard let newCategory else { return }
                if selectedCategory != newCategory {
                    selectedCategory = newCategory
                }
            }
            .onChange(of: enabledSources.map(\.key)) { _, keys in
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

    // MARK: - Left Sidebar

    private var sidebarNavigation: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(SettingsSidebarCategory.allCases) { category in
                    let isSelected = selectedCategory == category
                    Button {
                        selectedCategory = category
                    } label: {
                        HStack(spacing: 16) {
                            Image(systemName: category.systemImage)
                                .font(.title3.weight(.semibold))
                                .frame(width: 32, height: 32)
                            Text(category.title)
                                .font(.headline.weight(isSelected ? .bold : .medium))
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 20)
                        .frame(maxWidth: .infinity)
                        .frame(height: 68, alignment: .leading)
                    }
                    .buttonStyle(TVSidebarCategoryButtonStyle(isSelected: isSelected))
                    .focusEffectDisabled()
                    .focused($focusedSidebarCategory, equals: category)
                    .prefersDefaultFocus(isSelected, in: sidebarFocusScope)
                    // 焦点不在侧栏时只保留当前分类可聚焦：右侧面板左移只能落到所属分类，
                    // 焦点在侧栏内时全部启用，保证上下切换不受影响（dual-@FocusState 入口门控）。
                    .disabled(focusedSidebarCategory == nil && !isSelected)
                }
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - Right Detail Pane

    private var rightDetailPane: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    Color.clear
                        .frame(height: 1)
                        .id("settings-detail-top")

                    if let status = viewModel.statusMessage, !status.isEmpty {
                        bannerView(message: status, tint: .green, systemImage: "checkmark.circle.fill")
                    }
                    if let error = viewModel.errorMessage, !error.isEmpty {
                        bannerView(message: error, tint: .orange, systemImage: "exclamationmark.triangle.fill")
                    }

                    switch selectedCategory {
                    case .sources:
                        sourcesAndCompanionSection
                    case .listAppearance:
                        listDisplaySection
                    case .reading:
                        readingDefaultsSection
                    case .cache:
                        cacheManagementSection
                    case .proxy:
                        proxySettingsSection
                    case .helperCaptions:
                        helperCaptionsSection
                    case .about:
                        aboutSection
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
                .padding(.bottom, 48)
            }
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .onChange(of: selectedCategory) { _, _ in
                focusedItem = nil
                scrollProxy.scrollTo("settings-detail-top", anchor: .top)
            }
            .onChange(of: focusedItem) { _, newFocus in
                guard let newFocus,
                      let firstRow = orderedRows(for: selectedCategory).first,
                      newFocus.row == firstRow else {
                    return
                }
                withAnimation(.easeInOut(duration: 0.16)) {
                    scrollProxy.scrollTo("settings-detail-top", anchor: .top)
                }
            }
        }
        .tvRowFocusNavigation(
            focus: $focusedItem,
            orderedRows: orderedRows(for: selectedCategory),
            isMultiRowGrid: { $0 == .listFieldsGrid },
            snapToFirstRowOnExternalEntry: true,
            isItemFocusable: isSettingsItemFocusable(_:),
            preferredItem: preferredFocusItem(for:)
        )
    }

    private func orderedRows(for category: SettingsSidebarCategory) -> [SettingsFocusRow] {
        switch category {
        case .sources:
            return [.sourcesAndCompanion]
        case .listAppearance:
            var rows: [SettingsFocusRow] = [.listColumns, .listSourceSelector]
            if selectedDisplaySourceKey == nil || viewModel.hasCustomListDisplayFields(for: selectedDisplaySourceKey ?? "") {
                rows.append(.listReset)
            }
            rows.append(.listFieldsGrid)
            return rows
        case .reading:
            var rows: [SettingsFocusRow] = [.readingMode, .scrollDirection]
            if viewModel.defaultReadingMode.supportsPageWidthAdjustment {
                rows.append(.webtoonStep)
            }
            rows.append(.jogWheel)
            return rows
        case .cache:
            if viewModel.autoClearCacheEnabled {
                return [.cacheActions, .cacheAutoToggle, .cachePresets, .cacheRetentionPresets]
            }
            return [.cacheActions, .cacheAutoToggle, .cachePresets]
        case .proxy:
            var rows: [SettingsFocusRow] = [
                .proxyToggle,
                .proxyType,
                .proxyAuth
            ]
            rows.append(contentsOf: enabledSources.indices.map { .sourceProxyPolicy($0) })
            return rows
        case .helperCaptions:
            return [.helperCaptionsToggle]
        case .about:
            return []
        }
    }

    // MARK: - Category 1: 漫画源

    private var sourcesAndCompanionSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Button {
                navPath.append(.sourceManagement)
            } label: {
                HStack(spacing: 16) {
                    Image(systemName: "puzzlepiece.extension.fill")
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("漫画源管理")
                            .font(.headline)
                        Text("已安装 \(viewModel.sources.count) 个源 · 已启用 \(enabledSources.count) 个")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                }
                .padding(24)
            }
            .buttonStyle(TVSurfaceCardButtonStyle(cornerRadius: 16, focusScale: 1.02))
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
                        Text("手机扫码导入 Cookie/Session 或上传 .js 漫画源")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                }
                .padding(24)
            }
            .buttonStyle(TVSurfaceCardButtonStyle(cornerRadius: 16, focusScale: 1.02))
            .focused($focusedItem, equals: SettingsFocusID(row: .sourcesAndCompanion, index: 1, id: "lan"))
        }
        .tvFullWidthFocusSection()
    }

    // MARK: - Category 5: 代理设置

    private var proxySettingsSection: some View {
        VStack(alignment: .leading, spacing: 22) {
            globalProxySection

            if !enabledSources.isEmpty {
                enabledSourcesProxySection
            }
        }
    }

    private var globalProxySection: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Text("全局代理")
                    .font(.headline)

                Spacer()

                TVKnobSwitch(isOn: Binding(
                    get: { viewModel.proxyConfig.isEnabled },
                    set: { enabled in
                        viewModel.setProxyEnabled(enabled)
                    }
                ), label: "全局代理")
                .focused($focusedItem, equals: SettingsFocusID(row: .proxyToggle, index: 0, id: "proxy-toggle"))
            }
            .tvFullWidthFocusSection()

            HStack(spacing: 16) {
                ForEach(Array(ProxyType.allCases.enumerated()), id: \.element.id) { idx, proxyType in
                    Button(proxyType.displayName) {
                        viewModel.setProxyType(proxyType)
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: viewModel.proxyConfig.type == proxyType, tint: .blue))
                    .focused($focusedItem, equals: SettingsFocusID(row: .proxyType, index: idx, id: proxyType.rawValue))
                }

                TVAlignedTextField(
                    placeholder: "服务器地址（如 192.168.1.2）",
                    text: $proxyHostInput,
                    focusBinding: $focusedItem,
                    focusID: SettingsFocusID(row: .proxyType, index: ProxyType.allCases.count, id: "proxy-host"),
                    onEditingEnded: { autoSaveProxyConfiguration() }
                )

                TVAlignedTextField(
                    placeholder: "端口（7890）",
                    text: $proxyPortInput,
                    centered: true,
                    focusBinding: $focusedItem,
                    focusID: SettingsFocusID(row: .proxyType, index: ProxyType.allCases.count + 1, id: "proxy-port"),
                    onEditingEnded: { autoSaveProxyConfiguration() }
                )
                .frame(width: 260)

                Spacer(minLength: 0)
            }
            .tvFullWidthFocusSection()

            HStack(spacing: 16) {
                TVAlignedTextField(
                    placeholder: "用户名（可选）",
                    text: $proxyUsernameInput,
                    focusBinding: $focusedItem,
                    focusID: SettingsFocusID(row: .proxyAuth, index: 0, id: "proxy-user"),
                    onEditingEnded: { autoSaveProxyConfiguration() }
                )
                .frame(width: 320)

                TVAlignedTextField(
                    placeholder: "密码（可选）",
                    text: $proxyPasswordInput,
                    isSecure: true,
                    focusBinding: $focusedItem,
                    focusID: SettingsFocusID(row: .proxyAuth, index: 1, id: "proxy-pass"),
                    onEditingEnded: { autoSaveProxyConfiguration() }
                )
                .frame(width: 320)

                Spacer(minLength: 0)

                Button("重置") {
                    viewModel.resetProxyConfig()
                    // 重置后端口草稿置空：端口框与地址框一样显示灰色占位符
                    // 「端口（7890）」，默认端口只作为提示，不显示为真实文本。
                    syncProxyDraftFromViewModel(clearPortDraft: true)
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedItem, equals: SettingsFocusID(row: .proxyAuth, index: 2, id: "proxy-reset"))
            }
            .tvFullWidthFocusSection()

            if let portError = proxyPortValidationMessage {
                Text(portError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Text("仅作用于本应用内图片与漫画源请求（不修改系统网络设置）；需填写有效服务器地址与端口后生效。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(28)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
        .onDisappear {
            autoSaveProxyConfiguration()
        }
    }

    private var enabledSourcesProxySection: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("分源代理")
                    .font(.headline)
                Text("开启后该源独立使用代理，不受全局开关影响；关闭则跟随全局")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(Array(enabledSources.enumerated()), id: \.element.key) { idx, source in
                let isProxied = viewModel.proxyPolicy(for: source.key) == .proxied
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(source.name)
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                        Text(viewModel.proxyStatusCaption(for: source.key))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    TVKnobSwitch(isOn: Binding(
                        get: { isProxied },
                        set: { enabled in
                            viewModel.setProxyPolicy(enabled ? .proxied : .followGlobal, for: source.key)
                        }
                    ), label: source.name)
                    .focused($focusedItem, equals: SettingsFocusID(
                        row: .sourceProxyPolicy(idx),
                        index: 0,
                        id: "\(source.key)-proxy-toggle"
                    ))
                }
                .padding(.vertical, 4)
                .tvFullWidthFocusSection()
            }
        }
        .padding(28)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
    }

    /// 以 ViewModel 为准刷新代理草稿。`clearPortDraft` 为 true 时端口草稿置空，
    /// 让端口框像地址框一样显示灰色占位符「端口（7890）」而非真实文本。
    private func syncProxyDraftFromViewModel(clearPortDraft: Bool = false) {
        proxyHostInput = viewModel.proxyConfig.host
        proxyPortInput = clearPortDraft ? "" : String(viewModel.proxyConfig.port)
        proxyUsernameInput = viewModel.proxyConfig.username ?? ""
        proxyPasswordInput = viewModel.proxyConfig.password ?? ""
    }

    private var proxyPortValidationMessage: String? {
        let trimmed = proxyPortInput.trimmingCharacters(in: .whitespacesAndNewlines)
        // 空端口是合法状态：自动保存会回退到已保存/默认端口，因此不提示错误，
        // 与地址框留空显示占位符的行为保持一致。
        guard !trimmed.isEmpty else { return nil }
        guard let port = Int(trimmed), (1...65535).contains(port) else {
            return "端口需为 1–65535 之间的整数"
        }
        return nil
    }

    private func autoSaveProxyConfiguration() {
        let trimmedHost = proxyHostInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedPort = Int(proxyPortInput.trimmingCharacters(in: .whitespacesAndNewlines)) ?? viewModel.proxyConfig.port
        guard (1...65535).contains(parsedPort) else { return }
        var updated = viewModel.proxyConfig
        updated.host = trimmedHost
        updated.port = parsedPort
        let trimmedUser = proxyUsernameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.username = trimmedUser.isEmpty ? nil : trimmedUser
        updated.password = proxyPasswordInput.isEmpty ? nil : proxyPasswordInput
        guard updated != viewModel.proxyConfig else { return }
        viewModel.updateProxyConfig(updated)
    }

    // MARK: - Category 2: 列表外观

    private var listDisplaySection: some View {
        let fieldColumns = Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: 3)
        let supportedFields = viewModel.supportedListDisplayFields(for: selectedDisplaySourceKey)
        let activeFields = viewModel.listDisplayFields(for: selectedDisplaySourceKey)
        let range = ComicListDisplayPreferences.allowedColumnsRange

        return VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 18) {
                Text("每行显示漫画数量")
                    .font(.headline)

                TVWheelAdjustButton(
                    title: nil,
                    valueText: "\(viewModel.listColumnsPerRow) 本",
                    canDecrement: viewModel.listColumnsPerRow > range.lowerBound,
                    canIncrement: viewModel.listColumnsPerRow < range.upperBound,
                    tint: .blue,
                    focusBinding: $focusedItem,
                    focusID: SettingsFocusID(row: .listColumns, index: 0, id: "columns-wheel")
                ) { delta in
                    viewModel.setListColumnsPerRow(viewModel.listColumnsPerRow + delta)
                }

                Spacer()
            }
            .tvFullWidthFocusSection()

            VStack(alignment: .leading, spacing: 4) {
                Text("卡片标题下方展示字段")
                    .font(.headline)
                Text("最多选择 \(ComicListDisplayPreferences.maxSelectedFields) 项，已选 \(activeFields.count)/\(ComicListDisplayPreferences.maxSelectedFields)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            listSourceSelectorView

            listResetRow

            VStack(alignment: .leading, spacing: 12) {
                Text("「列表直出」零额外请求；带有「需额外加载详情 / 可能触发风控」的字段会逐卡请求详情接口。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: fieldColumns, spacing: 18) {
                    let fields = Array(supportedFields.enumerated())
                    ForEach(fields, id: \.element.id) { idx, field in
                        listDisplayFieldCard(idx: idx, field: field, activeFields: activeFields)
                    }
                }
            }
            .tvFullWidthFocusSection()
        }
        .padding(28)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
    }

    private var listSourceSelectorView: some View {
        let sources = enabledSources
        let selectedSourceName: String? = selectedDisplaySourceKey.flatMap { key in
            sources.first(where: { $0.key == key })?.name ?? key
        }
        let hasCustomSelected: Bool = {
            guard let key = selectedDisplaySourceKey else { return false }
            return viewModel.hasCustomListDisplayFields(for: key)
        }()

        return VStack(alignment: .leading, spacing: 10) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        Color.clear
                            .frame(width: 14, height: 1)
                            .id("list-sources-leading")

                        HStack(spacing: 12) {
                            let globalItem = SettingsFocusID(row: .listSourceSelector, index: 0, id: "__global__")
                            Button("全局") {
                                selectedDisplaySourceKey = nil
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: selectedDisplaySourceKey == nil, tint: .blue))
                            .focused($focusedItem, equals: globalItem)
                            .id(globalItem)

                            ForEach(Array(sources.enumerated()), id: \.element.key) { idx, source in
                                let isCustomized = viewModel.hasCustomListDisplayFields(for: source.key)
                                let isSelected = selectedDisplaySourceKey == source.key
                                let item = SettingsFocusID(row: .listSourceSelector, index: idx + 1, id: "src-\(source.key)")

                                Button {
                                    selectedDisplaySourceKey = source.key
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(source.name)
                                        if isCustomized {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.caption.weight(.bold))
                                        }
                                    }
                                }
                                .buttonStyle(TVPillButtonStyle(isSelected: isSelected, tint: .blue))
                                .focused($focusedItem, equals: item)
                                .id(item)
                            }
                        }

                        Color.clear
                            .frame(width: 14, height: 1)
                    }
                    .padding(.vertical, 12)
                }
                .padding(.horizontal, -14)
                .onChange(of: focusedItem) { _, newValue in
                    guard let newValue, newValue.row == .listSourceSelector else { return }
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if newValue.index == 0 {
                            proxy.scrollTo("list-sources-leading", anchor: .leading)
                        } else {
                            proxy.scrollTo(newValue, anchor: .center)
                        }
                    }
                    // 焦点在「全局 / 各漫画源」之间移动时，自动切换到该源对应的标签选项，
                    // 无需再按确定键。listResetRow 始终保留占位，避免行集合变化冲击焦点。
                    let newSourceKey: String?
                    if newValue.id == "__global__" {
                        newSourceKey = nil
                    } else if newValue.id.hasPrefix("src-") {
                        newSourceKey = String(newValue.id.dropFirst("src-".count))
                    } else {
                        newSourceKey = selectedDisplaySourceKey
                    }
                    if newSourceKey != selectedDisplaySourceKey {
                        selectedDisplaySourceKey = newSourceKey
                    }
                }
            }

            if let selectedSourceName {
                Text(hasCustomSelected
                    ? "当前编辑：「\(selectedSourceName)」专属字段配置（已覆盖全局）"
                    : "当前编辑：「\(selectedSourceName)」· 尚未定制，当前沿用全局；点选下方字段即可单独保存")
                    .font(.caption)
                    .foregroundStyle(hasCustomSelected ? .blue : .secondary)
            } else {
                Text("当前编辑：全局（未单独定制的漫画源将沿用此配置）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .tvFullWidthFocusSection()
    }

    private var listResetRow: some View {
        let sources = enabledSources
        let customSourceKey: String? = {
            guard let key = selectedDisplaySourceKey,
                  viewModel.hasCustomListDisplayFields(for: key) else {
                return nil
            }
            return key
        }()
        let customSourceName: String = customSourceKey.flatMap { key in
            sources.first(where: { $0.key == key })?.name ?? key
        } ?? ""

        return HStack(spacing: 16) {
            if selectedDisplaySourceKey != nil {
                if let customSourceKey {
                    Button {
                        viewModel.resetListDisplayFields(for: customSourceKey)
                        focusedItem = SettingsFocusID(row: .listSourceSelector, index: 0, id: "__global__")
                    } label: {
                        Label("清除「\(customSourceName)」定制", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(TVPillButtonStyle())
                    .focused($focusedItem, equals: SettingsFocusID(row: .listReset, index: 0, id: "list-reset-source"))
                }
            } else {
                Button {
                    viewModel.resetAllPerSourceListDisplayFields()
                    appViewModel.showToast("已清除所有漫画源定制，全部使用全局设置")
                } label: {
                    Label("全局设置", systemImage: "globe")
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedItem, equals: SettingsFocusID(row: .listReset, index: 0, id: "list-apply-global"))

                Button {
                    viewModel.resetGlobalListDisplayFields()
                } label: {
                    Label("恢复默认", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedItem, equals: SettingsFocusID(row: .listReset, index: 1, id: "list-reset"))
            }

            Spacer()
        }
        .frame(minHeight: 62, alignment: .leading)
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
        let sourceKey = selectedDisplaySourceKey
        let isZeroCost = field.isZeroCostListField(for: sourceKey)
        let costText = field.costBadgeText(for: sourceKey)
        let riskText = field.riskBadgeText(for: sourceKey)

        return Button {
            let changed = viewModel.toggleListDisplayField(field, for: sourceKey)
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
                    Text(costText)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (isZeroCost ? Color.blue : Color.orange).opacity(0.88),
                            in: Capsule()
                        )

                    if let riskText {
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
            .frame(maxWidth: .infinity)
            .frame(height: 132, alignment: .topLeading)
        }
        .buttonStyle(TVSurfaceCardButtonStyle(isSelected: isSelected))
        .focused($focusedItem, equals: focusItem)
    }

    // MARK: - Category 3: 阅读设置

    private var readingDefaultsSection: some View {
        let currentCategory = viewModel.defaultReadingMode.category
        let currentPagedDirection = PagedDirectionMode.resolve(
            storedRaw: storedPagedDirectionRaw.isEmpty ? nil : storedPagedDirectionRaw,
            fallbackMode: viewModel.defaultReadingMode
        )
        let currentPercent = Int((viewModel.webtoonWidthRatio * 100).rounded())

        return VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 14) {
                Text("默认阅读模式")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                HStack(spacing: 16) {
                    ForEach(Array(ReaderModeCategory.allCases.enumerated()), id: \.element) { idx, category in
                        Button(category.displayName) {
                            let targetMode = category.readingMode(pagedDirection: currentPagedDirection)
                            viewModel.setDefaultReadingMode(targetMode)
                            if let defaultDir = category.defaultPagedDirection,
                               category == .doublePageLeftToRight || category == .doublePageRightToLeft {
                                storedPagedDirectionRaw = defaultDir.rawValue
                            }
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: currentCategory == category, tint: .blue))
                        .focused($focusedItem, equals: SettingsFocusID(row: .readingMode, index: idx, id: category.rawValue))
                    }

                    Spacer()
                }
                .tvFullWidthFocusSection()
            }

            if currentCategory.isPaged {
                VStack(alignment: .leading, spacing: 14) {
                    Text("翻页方向")
                        .font(.headline)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 16) {
                        ForEach(Array(PagedDirectionMode.allCases.enumerated()), id: \.element) { idx, direction in
                            Button(direction.displayName) {
                                storedPagedDirectionRaw = direction.rawValue
                                if currentCategory == .singlePage {
                                    viewModel.setDefaultReadingMode(currentCategory.readingMode(pagedDirection: direction))
                                }
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: currentPagedDirection == direction, tint: .blue))
                            .focused($focusedItem, equals: SettingsFocusID(row: .scrollDirection, index: idx, id: "paged-\(direction.rawValue)"))
                        }
                        Spacer()
                    }
                    .tvFullWidthFocusSection()
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    Text("触控板滚动方向")
                        .font(.headline)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 16) {
                        ForEach(Array(ScrollDirectionMode.allCases.enumerated()), id: \.element) { idx, direction in
                            Button(direction.displayName) {
                                viewModel.setScrollDirection(direction)
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: viewModel.scrollDirection == direction, tint: .blue))
                            .focused($focusedItem, equals: SettingsFocusID(row: .scrollDirection, index: idx, id: "webtoon-\(direction.rawValue)"))
                        }
                        Spacer()
                    }
                    .tvFullWidthFocusSection()
                }
            }

            if viewModel.defaultReadingMode.supportsPageWidthAdjustment {
                VStack(alignment: .leading, spacing: 14) {
                    Text("图片宽度")
                        .font(.headline)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 16) {
                        TVWheelAdjustButton(
                            title: nil,
                            valueText: "\(currentPercent)%",
                            canDecrement: viewModel.webtoonWidthRatio > 0.301,
                            canIncrement: viewModel.webtoonWidthRatio < 0.999,
                            tint: .blue,
                            focusBinding: $focusedItem,
                            focusID: SettingsFocusID(row: .webtoonStep, index: 0, id: "webtoon-width-wheel")
                        ) { delta in
                            viewModel.setWebtoonWidthRatio(viewModel.webtoonWidthRatio + Double(delta) * 0.05)
                        }

                        Spacer()
                    }
                    .tvFullWidthFocusSection()
                }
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
                    .buttonStyle(TVPillButtonStyle(isSelected: viewModel.isJogWheelEnabled, tint: .blue))
                    .focused($focusedItem, equals: SettingsFocusID(row: .jogWheel, index: 0, id: "jog"))

                    if viewModel.isJogWheelEnabled {
                        Button {
                            isArcTimelinePreviewEnabled.toggle()
                        } label: {
                            Label(
                                isArcTimelinePreviewEnabled ? "预览开关：开启" : "预览开关：关闭",
                                systemImage: isArcTimelinePreviewEnabled ? "rectangle.stack.fill" : "rectangle.stack"
                            )
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: isArcTimelinePreviewEnabled, tint: .blue))
                        .focused($focusedItem, equals: SettingsFocusID(row: .jogWheel, index: 1, id: "arc-preview"))
                    }

                    Spacer()
                }
                .tvFullWidthFocusSection()

                if viewModel.isJogWheelEnabled {
                    Text("开启预览后单页/双页在底部显示悬浮预览图，条漫在右侧显示竖列预览；确定跳转，返回取消。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(28)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
    }

    // MARK: - Category 4: 缓存管理

    private var cacheManagementSection: some View {
        let maxBytes = max(1, viewModel.maxCacheSizeBytes)
        let usageRatio = min(1.0, max(0.0, Double(viewModel.cacheUsageBytes) / Double(maxBytes)))

        return VStack(alignment: .leading, spacing: 20) {
            cacheSummaryRow(usageRatio: usageRatio)
            cacheAutoClearRow
            cacheSizePresetsRow

            if viewModel.autoClearCacheEnabled {
                cacheAgePresetsRow
            }
        }
        .padding(28)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
    }

    private func cacheSummaryRow(usageRatio: Double) -> some View {
        HStack(spacing: 28) {
            CacheUsagePieChartView(
                usageRatio: usageRatio,
                usedText: viewModel.formattedCacheUsage,
                lastCleanupText: viewModel.formattedLastCacheCleanup
            )

            Spacer()

            Button(role: .destructive) {
                isClearCacheAlertPresented = true
            } label: {
                Label("清空缓存", systemImage: "trash")
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(TVPillButtonStyle(tint: .red))
            .focused($focusedItem, equals: SettingsFocusID(row: .cacheActions, index: 0, id: "clear-cache"))
        }
        .tvFullWidthFocusSection()
    }

    private var cacheAutoClearRow: some View {
        HStack(spacing: 12) {
            cacheRowLabel("自动清理缓存：")

            TVKnobSwitch(isOn: Binding(
                get: { viewModel.autoClearCacheEnabled },
                set: { enabled in
                    Task { await viewModel.setAutoClearCacheEnabled(enabled) }
                }
            ), label: "自动清理缓存")
            .focused($focusedItem, equals: SettingsFocusID(row: .cacheAutoToggle, index: 0, id: "auto-clear-toggle"))

            Spacer()
        }
        .tvFullWidthFocusSection()
    }

    private var cacheSizePresetsRow: some View {
        let presets = SettingsViewModel.allowedCacheMaxSizeMBPresets
        return HStack(spacing: 12) {
            cacheRowLabel("自动清理上限：")

            ForEach(Array(presets.enumerated()), id: \.element) { idx, mb in
                cachePresetButton(
                    title: "\(mb) MB",
                    isSelected: viewModel.maxCacheSizeMB == mb,
                    focusID: SettingsFocusID(row: .cachePresets, index: idx, id: "\(mb)")
                ) {
                    Task { await viewModel.setMaxCacheSizeMB(mb) }
                }
            }

            Spacer()
        }
        .tvFullWidthFocusSection()
    }

    private var cacheAgePresetsRow: some View {
        let presets = SettingsViewModel.allowedCacheMaxAgeDaysPresets
        return HStack(spacing: 12) {
            cacheRowLabel("自动清理间隔：")

            ForEach(Array(presets.enumerated()), id: \.element) { idx, days in
                cachePresetButton(
                    title: "\(days) 天",
                    isSelected: viewModel.cacheMaxAgeDays == days,
                    focusID: SettingsFocusID(row: .cacheRetentionPresets, index: idx, id: "\(days)")
                ) {
                    Task { await viewModel.setCacheMaxAgeDays(days) }
                }
            }

            Spacer()
        }
        .tvFullWidthFocusSection()
    }

    private func cacheRowLabel(_ title: String) -> some View {
        Text(title)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: 228, alignment: .leading)
    }

    private func cachePresetButton(
        title: String,
        isSelected: Bool,
        focusID: SettingsFocusID,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(TVPillButtonStyle(
            isSelected: isSelected,
            tint: .blue,
            horizontalPadding: 0,
            minWidth: 160
        ))
        .focused($focusedItem, equals: focusID)
    }

    // MARK: - Category 5: 说明显示

    private var helperCaptionsSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("小字提示说明开关")
                        .font(.headline)
                    Text("控制推荐、聚合搜索、书架、历史及阅读器中的次要辅助说明文字显示；关闭后设置页说明仍会保留。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                TVKnobSwitch(isOn: Binding(
                    get: { viewModel.showHelperCaptions },
                    set: { enabled in
                        viewModel.setShowHelperCaptions(enabled)
                    }
                ), label: "小字提示说明")
                .focused($focusedItem, equals: SettingsFocusID(row: .helperCaptionsToggle, index: 0, id: "helper-captions-toggle"))
            }
            .tvFullWidthFocusSection()
        }
        .padding(28)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
    }

    // MARK: - Category 6: 关于

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Venera tvOS 纯在线漫画阅读器")
                    .font(.headline)
                Text("原生复用 Venera .js 漫画源与 assets/init.js 运行时；专注大屏在线浏览、聚合搜索、源内账号书架、评论互动与 4K 在线阅读。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 40) {
                aboutQRCodeCard(title: "本项目仓库", urlString: "https://github.com/xj-201/venera-tvos")
                aboutQRCodeCard(title: "上游 Venera 仓库", urlString: "https://github.com/venera-app/venera")
                Spacer()
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
    }

    private func aboutQRCodeCard(title: String, urlString: String) -> some View {
        VStack(spacing: 10) {
            #if canImport(UIKit)
            if let pngData = LANCompanionServer.generateQRCodePNG(from: urlString, scale: 8),
               let uiImage = UIImage(data: pngData) {
                Image(uiImage: uiImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 200, height: 200)
                    .padding(12)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
            }
            #endif
            Text(title)
                .font(.callout.weight(.semibold))
            Text(urlString.replacingOccurrences(of: "https://", with: ""))
                .font(.caption)
                .foregroundStyle(.secondary)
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

    // MARK: - Focus Restoration

    /// 上次聚焦项在当前分类下是否仍存在且可聚焦（外部入口恢复焦点前的校验）。
    ///
    /// 只校验行是否在 `orderedRows` 里不够：停用/删除漫画源、切换阅读模式、关闭圆环手势等
    /// 都会让某个 ID 消失而所在行仍在，恢复旧 ID 会把 FocusState 写向不存在的控件。
    /// `TVRowFocusItem` 的合成 Hashable 把 index 计入身份，所以这里同时校验 (row, index, id)
    /// 三元组，确保与 `.focused(_:equals:)` 渲染时构造的焦点 ID 完全一致。
    private func isSettingsItemFocusable(_ item: SettingsFocusID) -> Bool {
        switch item.row {
        case .sourcesAndCompanion:
            return (item.id == "sources" && item.index == 0) || (item.id == "lan" && item.index == 1)
        case .proxyToggle:
            return item.id == "proxy-toggle" && item.index == 0
        case .proxyType:
            let types = ProxyType.allCases
            if item.id == "proxy-host" { return item.index == types.count }
            if item.id == "proxy-port" { return item.index == types.count + 1 }
            return types.indices.contains(item.index) && types[item.index].rawValue == item.id
        case .proxyAuth:
            switch item.id {
            case "proxy-user": return item.index == 0
            case "proxy-pass": return item.index == 1
            case "proxy-reset": return item.index == 2
            default: return false
            }
        case .sourceProxyPolicy(let idx):
            guard enabledSources.indices.contains(idx) else { return false }
            return item.index == 0 && item.id == "\(enabledSources[idx].key)-proxy-toggle"
        case .listColumns:
            return item.id == "columns-wheel" && item.index == 0
        case .listSourceSelector:
            if item.id == "__global__" { return item.index == 0 }
            guard item.id.hasPrefix("src-") else { return false }
            let key = String(item.id.dropFirst("src-".count))
            guard let idx = enabledSources.firstIndex(where: { $0.key == key }) else { return false }
            return item.index == idx + 1
        case .listReset:
            if let selectedKey = selectedDisplaySourceKey {
                return item.index == 0
                    && item.id == "list-reset-source"
                    && viewModel.hasCustomListDisplayFields(for: selectedKey)
            }
            if item.id == "list-apply-global" { return item.index == 0 }
            return item.id == "list-reset" && item.index == 1
        case .listFieldsGrid:
            let fields = viewModel.supportedListDisplayFields(for: selectedDisplaySourceKey)
            return fields.indices.contains(item.index) && fields[item.index].rawValue == item.id
        case .readingMode:
            let categories = ReaderModeCategory.allCases
            return categories.indices.contains(item.index) && categories[item.index].rawValue == item.id
        case .scrollDirection:
            if viewModel.defaultReadingMode.isPaged {
                let dirs = PagedDirectionMode.allCases
                return dirs.indices.contains(item.index) && "paged-\(dirs[item.index].rawValue)" == item.id
            }
            let dirs = ScrollDirectionMode.allCases
            return dirs.indices.contains(item.index) && "webtoon-\(dirs[item.index].rawValue)" == item.id
        case .webtoonStep:
            return item.id == "webtoon-width-wheel" && item.index == 0
        case .jogWheel:
            return (item.id == "jog" && item.index == 0)
                || (item.id == "arc-preview" && item.index == 1 && viewModel.isJogWheelEnabled)
        case .cacheActions:
            return item.id == "clear-cache" && item.index == 0
        case .cacheAutoToggle:
            return item.id == "auto-clear-toggle" && item.index == 0
        case .cachePresets:
            let presets = SettingsViewModel.allowedCacheMaxSizeMBPresets
            return presets.indices.contains(item.index) && "\(presets[item.index])" == item.id
        case .cacheRetentionPresets:
            let presets = SettingsViewModel.allowedCacheMaxAgeDaysPresets
            return presets.indices.contains(item.index) && "\(presets[item.index])" == item.id
        case .helperCaptionsToggle:
            return item.id == "helper-captions-toggle" && item.index == 0
        }
    }

    private func preferredFocusItem(for row: SettingsFocusRow) -> SettingsFocusID? {
        switch row {
        case .sourcesAndCompanion:
            return SettingsFocusID(row: .sourcesAndCompanion, index: 0, id: "sources")
        case .proxyToggle:
            return SettingsFocusID(row: .proxyToggle, index: 0, id: "proxy-toggle")
        case .proxyType:
            let types = ProxyType.allCases
            if let idx = types.firstIndex(of: viewModel.proxyConfig.type) {
                return SettingsFocusID(row: .proxyType, index: idx, id: types[idx].rawValue)
            }
            return SettingsFocusID(row: .proxyType, index: 0, id: types[0].rawValue)
        case .proxyAuth:
            return SettingsFocusID(row: .proxyAuth, index: 0, id: "proxy-user")
        case .sourceProxyPolicy(let idx):
            guard enabledSources.indices.contains(idx) else { return nil }
            let source = enabledSources[idx]
            return SettingsFocusID(
                row: .sourceProxyPolicy(idx),
                index: 0,
                id: "\(source.key)-proxy-toggle"
            )
        case .listColumns:
            return SettingsFocusID(row: .listColumns, index: 0, id: "columns-wheel")
        case .listSourceSelector:
            let sources = enabledSources
            if let selectedKey = selectedDisplaySourceKey,
               let idx = sources.firstIndex(where: { $0.key == selectedKey }) {
                return SettingsFocusID(row: .listSourceSelector, index: idx + 1, id: "src-\(selectedKey)")
            }
            return SettingsFocusID(row: .listSourceSelector, index: 0, id: "__global__")
        case .listReset:
            if let selectedKey = selectedDisplaySourceKey {
                return viewModel.hasCustomListDisplayFields(for: selectedKey)
                    ? SettingsFocusID(row: .listReset, index: 0, id: "list-reset-source")
                    : nil
            }
            return SettingsFocusID(row: .listReset, index: 0, id: "list-apply-global")
        case .listFieldsGrid:
            let fields = viewModel.supportedListDisplayFields(for: selectedDisplaySourceKey)
            guard !fields.isEmpty else { return nil }
            let activeFields = viewModel.listDisplayFields(for: selectedDisplaySourceKey)
            if let selected = activeFields.first,
               let idx = fields.firstIndex(of: selected) {
                return SettingsFocusID(row: .listFieldsGrid, index: idx, id: selected.rawValue)
            }
            return SettingsFocusID(row: .listFieldsGrid, index: 0, id: fields[0].rawValue)
        case .readingMode:
            let categories = ReaderModeCategory.allCases
            if let idx = categories.firstIndex(of: viewModel.defaultReadingMode.category) {
                return SettingsFocusID(row: .readingMode, index: idx, id: categories[idx].rawValue)
            }
            return SettingsFocusID(row: .readingMode, index: 0, id: categories[0].rawValue)
        case .scrollDirection:
            if viewModel.defaultReadingMode.isPaged {
                let currentPagedDirection = PagedDirectionMode.resolve(
                    storedRaw: storedPagedDirectionRaw.isEmpty ? nil : storedPagedDirectionRaw,
                    fallbackMode: viewModel.defaultReadingMode
                )
                let dirs = PagedDirectionMode.allCases
                if let idx = dirs.firstIndex(of: currentPagedDirection) {
                    return SettingsFocusID(row: .scrollDirection, index: idx, id: "paged-\(dirs[idx].rawValue)")
                }
                return SettingsFocusID(row: .scrollDirection, index: 0, id: "paged-\(dirs[0].rawValue)")
            }
            let dirs = ScrollDirectionMode.allCases
            if let idx = dirs.firstIndex(of: viewModel.scrollDirection) {
                return SettingsFocusID(row: .scrollDirection, index: idx, id: "webtoon-\(dirs[idx].rawValue)")
            }
            return SettingsFocusID(row: .scrollDirection, index: 0, id: "webtoon-\(dirs[0].rawValue)")
        case .webtoonStep:
            guard viewModel.defaultReadingMode.supportsPageWidthAdjustment else { return nil }
            return SettingsFocusID(row: .webtoonStep, index: 0, id: "webtoon-width-wheel")
        case .jogWheel:
            return SettingsFocusID(row: .jogWheel, index: 0, id: "jog")
        case .cacheActions:
            return SettingsFocusID(row: .cacheActions, index: 0, id: "clear-cache")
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
            return SettingsFocusID(row: .helperCaptionsToggle, index: 0, id: "helper-captions-toggle")
        }
    }
}

// MARK: - Left Sidebar Button Style & Cache Pie Chart

private struct TVSidebarCategoryButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        TVSidebarCategoryLabel(
            configuration: configuration,
            isSelected: isSelected
        )
    }
}

private struct TVSidebarCategoryLabel: View {
    let configuration: ButtonStyleConfiguration
    let isSelected: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        configuration.label
            .foregroundStyle(isFocused ? .white : (isSelected ? .white : .secondary))
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        isFocused
                            ? LinearGradient(
                                colors: [Color.blue.opacity(0.92), Color.blue.opacity(0.72)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            : LinearGradient(
                                colors: [Color.white.opacity(isSelected ? 0.14 : 0.04), Color.white.opacity(isSelected ? 0.08 : 0.02)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                    )
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isFocused ? Color.white.opacity(0.85) : Color.white.opacity(isSelected ? 0.24 : 0.06),
                        lineWidth: isFocused ? 2.5 : 1
                    )
            }
            .scaleEffect(isFocused ? 1.03 : 1.0)
            .shadow(color: isFocused ? Color.black.opacity(0.45) : .clear, radius: 14, y: 6)
            .animation(.easeOut(duration: 0.16), value: isFocused)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

private struct CacheUsagePieChartView: View {
    let usageRatio: Double
    let usedText: String
    let lastCleanupText: String?

    var body: some View {
        let clamped = min(1.0, max(0.0, usageRatio))
        let endAngle = Angle.degrees(-90 + clamped * 360)
        let accentColor: Color = clamped > 0.85 ? .orange : .blue

        HStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.14))

                if clamped > 0 {
                    Path { path in
                        let center = CGPoint(x: 46, y: 46)
                        path.move(to: center)
                        path.addArc(
                            center: center,
                            radius: 46,
                            startAngle: .degrees(-90),
                            endAngle: endAngle,
                            clockwise: false
                        )
                        path.closeSubpath()
                    }
                    .fill(accentColor)
                }

                Circle()
                    .fill(Color.black.opacity(0.45))
                    .frame(width: 44, height: 44)

                Text("\(Int((clamped * 100).rounded()))%")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 92, height: 92)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(accentColor)
                        .frame(width: 10, height: 10)
                    Text("已用 \(usedText)")
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Text("上次清理 \(lastCleanupText ?? "暂无记录")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}

extension SettingsViewModel {
    /// Caption shown under a source's proxy switch in Settings.
    /// When the global proxy is enabled, every source shows the same follow-global
    /// caption regardless of its own per-source policy; actual routing still follows
    /// `effectiveProxyStatusText` / `NetworkClient.shouldUseProxy`.
    func proxyStatusCaption(for sourceKey: String) -> String {
        guard proxyConfig.isEnabled else {
            return effectiveProxyStatusText(for: sourceKey)
        }
        return proxyConfig.isEffectivelyActive
            ? "跟随全局（已开启 · \(proxyConfig.trimmedHost):\(proxyConfig.port)）"
            : "跟随全局（未配置服务器）"
    }
}
