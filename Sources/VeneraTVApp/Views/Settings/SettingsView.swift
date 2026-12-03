import SwiftUI
import VeneraCore

/// Navigation routes inside the Settings tab.
enum SettingsRoute: Hashable {
    case sourceManagement
    case sourceDetail(sourceKey: String)
}

private enum SettingsFocusRow: Hashable {
    case sourcesAndCompanion
    case listColumns
    case listFieldsGrid
    case listReset
    case readingMode
    case scrollDirection
    case webtoonStep
    case webtoonPresets
    case jogWheel
    case cacheActions
    case cachePresets
}

/// Tab 5: Settings screen for source management, LAN QR companion, reading defaults,
/// and online image cache limits/clearing.
/// Intentionally omits proxy/DNS settings, WebDAV sync, and offline downloads.
struct SettingsView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SettingsViewModel

    @State private var navPath: [SettingsRoute] = []
    @State private var isClearCacheAlertPresented = false
    private typealias SettingsFocusID = TVRowFocusItem<SettingsFocusRow>
    @FocusState private var focusedItem: SettingsFocusID?

    private let cachePresetsMB = [256, 512, 1024, 2048]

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
                            Text("手机扫码导入 Cookie/Session 或上传 .js 漫画源")
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
        let columnOptions = Array(ComicListDisplayPreferences.allowedColumnsRange)
        let fieldColumns = Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: 3)

        return VStack(alignment: .leading, spacing: 18) {
            Text("列表与卡片展示")
                .font(.title3.weight(.bold))

            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("每行显示漫画数量（当前：\(viewModel.listColumnsPerRow) 本）")
                        .font(.headline)

                    HStack(spacing: 14) {
                        ForEach(Array(columnOptions.enumerated()), id: \.element) { idx, cols in
                            let item = SettingsFocusID(row: .listColumns, index: idx, id: "\(cols)")
                            Button("\(cols) 本 / 行") {
                                viewModel.setListColumnsPerRow(cols)
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: viewModel.listColumnsPerRow == cols))
                            .focused($focusedItem, equals: item)
                        }
                    }
                }
                .tvFullWidthFocusSection()

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("卡片标题下方展示字段（最多选择 \(ComicListDisplayPreferences.maxSelectedFields) 项，已选 \(viewModel.listDisplayFields.count)/\(ComicListDisplayPreferences.maxSelectedFields)）")
                            .font(.headline)
                        Spacer()
                    }

                    LazyVGrid(columns: fieldColumns, spacing: 18) {
                        let fields = Array(ComicListDisplayField.allCases.enumerated())
                        ForEach(fields, id: \.element.id) { idx, field in
                            listDisplayFieldCard(idx: idx, field: field)
                        }
                    }
                }
                .tvFullWidthFocusSection()

                HStack {
                    Button {
                        viewModel.resetListDisplayDefaults()
                    } label: {
                        Label("恢复默认列表展示（5 本 / 行 · 副标题 + 标签）", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(TVPillButtonStyle())
                    .focused($focusedItem, equals: SettingsFocusID(row: .listReset, index: 0, id: "list-reset"))

                    Spacer()
                }
                .tvFullWidthFocusSection()
            }
            .padding(28)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private func listDisplayFieldCard(idx: Int, field: ComicListDisplayField) -> some View {
        let selectedIndex = viewModel.listDisplayFields.firstIndex(of: field)
        let isSelected = selectedIndex != nil
        let focusItem = SettingsFocusID(row: .listFieldsGrid, index: idx, id: field.rawValue)

        return Button {
            let changed = viewModel.toggleListDisplayField(field)
            if !changed {
                appViewModel.showToast("最多只能选择 \(ComicListDisplayPreferences.maxSelectedFields) 个卡片展示字段")
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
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

                Text(field.summaryDescription)
                    .font(.caption2)
                    .opacity(0.8)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(TVSurfaceCardButtonStyle(isSelected: isSelected))
        .focused($focusedItem, equals: focusItem)
    }

    private var readingDefaultsSection: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("阅读默认设置")
                .font(.title3.weight(.bold))

            VStack(alignment: .leading, spacing: 14) {
                Text("默认阅读模式")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 16) {
                            ForEach(Array(ReadingMode.allCases.enumerated()), id: \.element) { idx, mode in
                                let item = SettingsFocusID(row: .readingMode, index: idx, id: mode.rawValue)
                                Button(mode.displayName) {
                                    viewModel.setDefaultReadingMode(mode)
                                }
                                .buttonStyle(TVPillButtonStyle(isSelected: viewModel.defaultReadingMode == mode))
                                .focused($focusedItem, equals: item)
                                .id(item)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .onChange(of: focusedItem) { _, newValue in
                        if let newValue, newValue.row == .readingMode {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                proxy.scrollTo(newValue, anchor: newValue.index == 0 ? .leading : .center)
                            }
                        }
                    }
                }
                .tvFullWidthFocusSection()
            }

            VStack(alignment: .leading, spacing: 14) {
                Text("触控板滑动 / 滚动方向")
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
                    }
                    .buttonStyle(TVPillButtonStyle(tint: .orange))
                    .focused($focusedItem, equals: SettingsFocusID(row: .webtoonStep, index: 0, id: "minus"))
                    .disabled(viewModel.webtoonWidthRatio <= 0.301)

                    Button("+5%") {
                        viewModel.setWebtoonWidthRatio(viewModel.webtoonWidthRatio + 0.05)
                    }
                    .buttonStyle(TVPillButtonStyle(tint: .orange))
                    .focused($focusedItem, equals: SettingsFocusID(row: .webtoonStep, index: 1, id: "plus"))
                    .disabled(viewModel.webtoonWidthRatio >= 0.999)
                }
                .tvFullWidthFocusSection()

                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(Array(WebtoonWidthPreset.allCases.enumerated()), id: \.element) { idx, preset in
                                let selected = abs(viewModel.webtoonWidthRatio - preset.rawValue) < 0.025
                                let item = SettingsFocusID(row: .webtoonPresets, index: idx, id: "\(preset.rawValue)")
                                Button(preset.displayName) {
                                    viewModel.setWebtoonWidthRatio(preset.rawValue)
                                }
                                .buttonStyle(TVPillButtonStyle(isSelected: selected, tint: .orange))
                                .focused($focusedItem, equals: item)
                                .id(item)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .onChange(of: focusedItem) { _, newValue in
                        if let newValue, newValue.row == .webtoonPresets {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                proxy.scrollTo(newValue, anchor: newValue.index == 0 ? .leading : .center)
                            }
                        }
                    }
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
                }
                .tvFullWidthFocusSection()
            }
        }
    }

    private var cacheManagementSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("在线图片缓存")
                .font(.title3.weight(.bold))

            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("当前缓存占用：\(viewModel.formattedCacheUsage)")
                            .font(.headline)
                        Text("缓存上限：\(viewModel.maxCacheSizeMB) MB（仅用于在线阅读加速，不保存离线下载）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
                        Label("清除图片缓存", systemImage: "trash")
                    }
                    .buttonStyle(TVPillButtonStyle(tint: .red))
                    .focused($focusedItem, equals: SettingsFocusID(row: .cacheActions, index: 1, id: "clear-cache"))
                }
                .tvFullWidthFocusSection()

                HStack(spacing: 16) {
                    Text("磁盘上限：")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    ForEach(Array(cachePresetsMB.enumerated()), id: \.element) { idx, mb in
                        Button("\(mb) MB") {
                            Task { await viewModel.setMaxCacheSizeMB(mb) }
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: viewModel.maxCacheSizeMB == mb))
                        .focused($focusedItem, equals: SettingsFocusID(row: .cachePresets, index: idx, id: "\(mb)"))
                    }
                }
                .tvFullWidthFocusSection()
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
            let columnOptions = Array(ComicListDisplayPreferences.allowedColumnsRange)
            if let idx = columnOptions.firstIndex(of: viewModel.listColumnsPerRow) {
                return SettingsFocusID(row: .listColumns, index: idx, id: "\(columnOptions[idx])")
            }
            return SettingsFocusID(row: .listColumns, index: 0, id: "\(columnOptions[0])")
        case .listFieldsGrid:
            let fields = ComicListDisplayField.allCases
            if let selected = viewModel.listDisplayFields.first,
               let idx = fields.firstIndex(of: selected) {
                return SettingsFocusID(row: .listFieldsGrid, index: idx, id: selected.rawValue)
            }
            return SettingsFocusID(row: .listFieldsGrid, index: 0, id: fields[0].rawValue)
        case .listReset:
            return SettingsFocusID(row: .listReset, index: 0, id: "list-reset")
        case .readingMode:
            let modes = ReadingMode.allCases
            if let idx = modes.firstIndex(of: viewModel.defaultReadingMode) {
                return SettingsFocusID(row: .readingMode, index: idx, id: modes[idx].rawValue)
            }
            return SettingsFocusID(row: .readingMode, index: 0, id: modes[0].rawValue)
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
        case .webtoonPresets:
            let presets = WebtoonWidthPreset.allCases
            if let idx = presets.firstIndex(where: { abs(viewModel.webtoonWidthRatio - $0.rawValue) < 0.025 }) {
                return SettingsFocusID(row: .webtoonPresets, index: idx, id: "\(presets[idx].rawValue)")
            }
            return SettingsFocusID(row: .webtoonPresets, index: 0, id: "\(presets[0].rawValue)")
        case .jogWheel:
            return SettingsFocusID(row: .jogWheel, index: 0, id: "jog")
        case .cacheActions:
            return SettingsFocusID(row: .cacheActions, index: 0, id: "refresh-cache")
        case .cachePresets:
            if let idx = cachePresetsMB.firstIndex(of: viewModel.maxCacheSizeMB) {
                return SettingsFocusID(row: .cachePresets, index: idx, id: "\(cachePresetsMB[idx])")
            }
            return SettingsFocusID(row: .cachePresets, index: 0, id: "\(cachePresetsMB[0])")
        }
    }
}

extension SettingsFocusRow: CaseIterable {}
