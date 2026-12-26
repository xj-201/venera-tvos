import SwiftUI
import VeneraCore

private enum SourceManagementFocusRow: Hashable {
    case importHeader
    case indexHeader
    case indexEntry(Int)
    case emptyFetch
    case sourceRow(Int)
}

/// Manages installed `.js` comic sources: URL import, LAN upload entry, enable/disable,
/// reload, delete, and navigation into per-source settings & account login.
struct SourceManagementView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SettingsViewModel
    let onOpenSourceDetail: (String) -> Void

    @State private var importURLString = ""
    @State private var pendingDeleteSource: ComicSourceDescriptor?
    @State private var pendingDeleteLocalCount: Int?
    @State private var isSourceOrderPresented = false
    private typealias SourceManagementFocusID = TVRowFocusItem<SourceManagementFocusRow>
    @FocusState private var focusedItem: SourceManagementFocusID?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                importHeaderSection

                if !viewModel.sourceLoadErrors.isEmpty {
                    loadErrorsSection
                }

                if !viewModel.indexEntries.isEmpty {
                    sourceIndexSection
                }

                if viewModel.sources.isEmpty && viewModel.indexEntries.isEmpty {
                    VStack(spacing: 18) {
                        Image(systemName: "puzzlepiece.extension")
                            .font(.system(size: 56))
                            .foregroundStyle(.secondary)
                        Text("尚未安装漫画源")
                            .font(.title3.weight(.semibold))
                        Text("点击「拉取官方源库」直接安装，或使用「扫码上传 .js」从手机导入漫画源。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 680)
                        Button("拉取官方源库") {
                            Task { await viewModel.fetchSourceIndex() }
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: true))
                        .focused($focusedItem, equals: SourceManagementFocusID(row: .emptyFetch, index: 0, id: "fetch-empty"))
                        .padding(.top, 6)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(48)
                    .tvFullWidthFocusSection()
                } else if !viewModel.sources.isEmpty {
                    sourcesListSection
                }
            }
            .padding(.vertical, TVLayout.verticalPadding)
            .padding(.horizontal, TVLayout.horizontalPadding)
        }
        .toolbar(.hidden, for: .navigationBar)
        .tvRowFocusNavigation(
            focus: $focusedItem,
            orderedRows: orderedManagementRows,
            snapToFirstRowOnExternalEntry: true,
            isItemFocusable: isManagementItemFocusable(_:),
            preferredItem: preferredManagementItem(for:)
        )
        .sheet(isPresented: $isSourceOrderPresented) {
            SourceOrderSheet(
                appViewModel: appViewModel,
                title: "漫画源排序管理",
                sources: viewModel.sources
            )
        }
        .alert(
            "确认删除漫画源？",
            isPresented: Binding(
                get: { pendingDeleteSource != nil },
                set: { if !$0 { pendingDeleteSource = nil; pendingDeleteLocalCount = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                pendingDeleteSource = nil
                pendingDeleteLocalCount = nil
            }
            Button("删除", role: .destructive) {
                if let target = pendingDeleteSource {
                    pendingDeleteSource = nil
                    pendingDeleteLocalCount = nil
                    Task { await viewModel.deleteSource(key: target.key) }
                }
            }
        } message: {
            Text(deleteConfirmationMessage)
        }
    }

    private var deleteConfirmationMessage: String {
        guard let target = pendingDeleteSource else { return "" }
        var message = "将移除「\(target.name)」及其本地凭据与设置数据。"
        if !target.supportsFavorites {
            if let count = pendingDeleteLocalCount, count > 0 {
                message += "\n该源在本地书架中的 \(count) 本收藏漫画也会一并移除。"
            } else {
                message += "\n该源在本地书架中的收藏漫画也会一并移除。"
            }
        }
        return message
    }

    private var importHeaderSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("导入与重载")
                .font(.headline)
                .foregroundStyle(.secondary)

            if let status = viewModel.statusMessage, !status.isEmpty {
                managementBanner(message: status, tint: .green, systemImage: "checkmark.circle.fill")
                    .task(id: status) {
                        try? await Task.sleep(for: .seconds(4))
                        if viewModel.statusMessage == status { viewModel.statusMessage = nil }
                    }
            }
            if let error = viewModel.errorMessage, !error.isEmpty {
                managementBanner(message: error, tint: .orange, systemImage: "exclamationmark.triangle.fill")
                    .task(id: error) {
                        try? await Task.sleep(for: .seconds(6))
                        if viewModel.errorMessage == error { viewModel.errorMessage = nil }
                    }
            }

            HStack(spacing: 18) {
                TextField("输入 .js 漫画源或 index.json URL", text: $importURLString)
                    .focused($focusedItem, equals: SourceManagementFocusID(row: .importHeader, index: 0, id: "url-input"))
                    .submitLabel(.done)
                    .onSubmit {
                        guard !viewModel.isImportingSource else { return }
                        Task {
                            let ok = await viewModel.importSource(fromURL: importURLString)
                            if ok { importURLString = "" }
                        }
                    }

                Button {
                    Task { await viewModel.fetchSourceIndex() }
                } label: {
                    Label(viewModel.isLoadingIndex ? "拉取中…" : "官方源库", systemImage: "tray.and.arrow.down")
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedItem, equals: SourceManagementFocusID(row: .importHeader, index: 1, id: "official-index"))
                .disabled(viewModel.isLoadingIndex)

                Button {
                    Task { await appViewModel.presentLANCompanion() }
                } label: {
                    Label("扫码上传 .js", systemImage: "qrcode")
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedItem, equals: SourceManagementFocusID(row: .importHeader, index: 2, id: "lan-upload"))

                Button {
                    Task { await viewModel.reloadSources() }
                } label: {
                    Label(viewModel.isReloadingSources ? "重载中…" : "全部重载", systemImage: "arrow.clockwise")
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedItem, equals: SourceManagementFocusID(row: .importHeader, index: 3, id: "reload-all"))
                .disabled(viewModel.isReloadingSources)
            }
        }
        .padding(24)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
        .tvFullWidthFocusSection()
    }

    private func managementBanner(message: String, tint: Color, systemImage: String) -> some View {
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

    private var loadErrorsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("部分漫画源加载失败", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)

            ForEach(viewModel.sourceLoadErrors.sorted(by: { $0.key < $1.key }), id: \.key) { fileName, err in
                Text("• \(fileName): \(err)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
    }

    private var sourceIndexSection: some View {
        let installedKeys = Set(viewModel.sources.map(\.key))
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("可选漫画源仓库 (\(viewModel.indexEntries.count))", systemImage: "list.bullet.rectangle")
                    .font(.headline)
                Spacer()
                Button("收起列表") {
                    viewModel.indexEntries = []
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedItem, equals: SourceManagementFocusID(row: .indexHeader, index: 0, id: "collapse-index"))
            }
            .tvFullWidthFocusSection()

            LazyVStack(spacing: 14) {
                ForEach(Array(viewModel.indexEntries.enumerated()), id: \.element.id) { idx, entry in
                    let isInstalled = entry.key.map { installedKeys.contains($0) } ?? false
                    HStack(spacing: 18) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 10) {
                                Text(entry.name)
                                    .font(.headline)
                                if let version = entry.version {
                                    Text("v\(version)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if let desc = entry.description {
                                Text(desc)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }

                        Spacer()

                        Button(isInstalled ? "重新安装" : "安装") {
                            Task {
                                _ = await viewModel.installIndexEntry(entry)
                            }
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: !isInstalled))
                        .focused($focusedItem, equals: SourceManagementFocusID(row: .indexEntry(idx), index: 0, id: entry.id))
                        .disabled(viewModel.isImportingSource)
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
                    .tvFullWidthFocusSection()
                }
            }
        }
        .padding(24)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 20))
    }

    private var sourcesListSection: some View {
        LazyVStack(spacing: 18) {
            ForEach(Array(viewModel.sources.enumerated()), id: \.element.id) { idx, source in
                HStack(spacing: 20) {
                    Button {
                        onOpenSourceDetail(source.key)
                    } label: {
                        HStack(spacing: 18) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 12) {
                                    Text(source.name)
                                        .font(.headline)
                                    Text("v\(source.version)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if !source.isEnabled {
                                        Text("已停用")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 3)
                                            .background(.gray.opacity(0.3), in: Capsule())
                                    } else if viewModel.isProxyEffectivelyActive(for: source.key) {
                                        Text("代理")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.blue)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 3)
                                            .background(Color.blue.opacity(0.18), in: Capsule())
                                    } else if viewModel.proxyPolicy(for: source.key) == .direct {
                                        Text("直连")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 3)
                                            .background(.gray.opacity(0.24), in: Capsule())
                                    }
                                }

                                Text(capabilitySummary(for: source))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            authBadge(for: source)

                            Image(systemName: "chevron.right")
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 18)
                    }
                    .buttonStyle(TVSurfaceCardButtonStyle())
                    .focused($focusedItem, equals: SourceManagementFocusID(row: .sourceRow(idx), index: 0, id: "detail-\(source.key)"))
                    .contextMenu {
                        Button("置顶漫画源") {
                            Task { await appViewModel.moveSourceToFirst(key: source.key) }
                        }
                        Button("上移一位") {
                            Task { await appViewModel.moveSource(key: source.key, step: -1) }
                        }
                        Button("下移一位") {
                            Task { await appViewModel.moveSource(key: source.key, step: 1) }
                        }
                        Button("打开源排序管理") {
                            isSourceOrderPresented = true
                        }
                    }

                    Button(source.isEnabled ? "停用" : "启用") {
                        Task {
                            await viewModel.setSourceEnabled(!source.isEnabled, sourceKey: source.key)
                        }
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: source.isEnabled))
                    .focused($focusedItem, equals: SourceManagementFocusID(row: .sourceRow(idx), index: 1, id: "toggle-\(source.key)"))

                    Button(role: .destructive) {
                        guard pendingDeleteSource == nil else { return }
                        // Resolve the local favorite count before presenting the alert so the
                        // message includes it (SwiftUI fixes alert text at presentation time).
                        Task {
                            let count = source.supportsFavorites
                                ? 0
                                : await viewModel.localFavoriteCount(sourceKey: source.key)
                            pendingDeleteLocalCount = count
                            pendingDeleteSource = source
                        }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(TVPillButtonStyle(tint: .red))
                    .focused($focusedItem, equals: SourceManagementFocusID(row: .sourceRow(idx), index: 2, id: "delete-\(source.key)"))
                }
                .tvFullWidthFocusSection()
            }
        }
    }

    private var orderedManagementRows: [SourceManagementFocusRow] {
        var rows: [SourceManagementFocusRow] = [.importHeader]
        if !viewModel.indexEntries.isEmpty {
            rows.append(.indexHeader)
            rows.append(contentsOf: viewModel.indexEntries.indices.map { .indexEntry($0) })
        }
        if viewModel.sources.isEmpty && viewModel.indexEntries.isEmpty {
            rows.append(.emptyFetch)
        } else {
            rows.append(contentsOf: viewModel.sources.indices.map { .sourceRow($0) })
        }
        return rows
    }

    private func preferredManagementItem(for row: SourceManagementFocusRow) -> SourceManagementFocusID? {
        switch row {
        case .importHeader:
            return SourceManagementFocusID(row: .importHeader, index: 0, id: "url-input")
        case .indexHeader:
            return SourceManagementFocusID(row: .indexHeader, index: 0, id: "collapse-index")
        case .indexEntry(let idx):
            guard viewModel.indexEntries.indices.contains(idx) else { return nil }
            return SourceManagementFocusID(row: .indexEntry(idx), index: 0, id: viewModel.indexEntries[idx].id)
        case .emptyFetch:
            return SourceManagementFocusID(row: .emptyFetch, index: 0, id: "fetch-empty")
        case .sourceRow(let idx):
            guard viewModel.sources.indices.contains(idx) else { return nil }
            return SourceManagementFocusID(row: .sourceRow(idx), index: 0, id: "detail-\(viewModel.sources[idx].key)")
        }
    }

    /// 上次聚焦项在本页是否仍存在且可聚焦：加载/导入中的按钮处于 disabled，
    /// 排序、删除、刷新后同一索引下的源/条目也可能已换成别的 key。
    /// 外部入口恢复焦点前按 `item.id` 校验，避免把 FocusState 写向已消失或禁用控件。
    private func isManagementItemFocusable(_ item: SourceManagementFocusID) -> Bool {
        switch item.row {
        case .importHeader:
            switch item.id {
            case "url-input": return item.index == 0
            case "official-index": return item.index == 1 && !viewModel.isLoadingIndex
            case "lan-upload": return item.index == 2
            case "reload-all": return item.index == 3 && !viewModel.isReloadingSources
            default: return false
            }
        case .indexHeader:
            return item.id == "collapse-index" && item.index == 0
        case .indexEntry(let idx):
            guard viewModel.indexEntries.indices.contains(idx) else { return false }
            return item.index == 0 && item.id == viewModel.indexEntries[idx].id && !viewModel.isImportingSource
        case .emptyFetch:
            return item.id == "fetch-empty" && item.index == 0
        case .sourceRow(let idx):
            guard viewModel.sources.indices.contains(idx) else { return false }
            let key = viewModel.sources[idx].key
            switch item.id {
            case "detail-\(key)": return item.index == 0
            case "toggle-\(key)": return item.index == 1
            case "delete-\(key)": return item.index == 2
            default: return false
            }
        }
    }

    private func capabilitySummary(for source: ComicSourceDescriptor) -> String {
        var tags: [String] = ["key: \(source.key)"]
        if source.supportsExplore { tags.append("推荐") }
        if source.supportsCategory { tags.append("分类") }
        if source.supportsSearch { tags.append("搜索") }
        if source.supportsFavorites { tags.append("书架") }
        if source.supportsComments { tags.append("评论") }
        return tags.joined(separator: " · ")
    }

    @ViewBuilder
    private func authBadge(for source: ComicSourceDescriptor) -> some View {
        if source.account == nil {
            Text("无需账号")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if viewModel.authStates[source.key]?.isLoggedIn == true {
            Label("已登录", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        } else {
            Label("未登录", systemImage: "person.crop.circle")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }
}

private enum SourceDetailFocusRow: Hashable {
    case accountLogout
    case passwordUsername
    case passwordSecret
    case passwordSubmit
    case cookieField(Int)
    case cookieSubmit
    case qrLogin
    case proxyPolicy
    case settingItem(Int)
}

/// Per-source settings and account management screen (`ComicSource.settings` + `ComicSource.account`).
struct SourceDetailSettingsView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SettingsViewModel
    let source: ComicSourceDescriptor

    @State private var usernameInput = ""
    @State private var passwordInput = ""
    @State private var cookieInputs: [String: String] = [:]
    @State private var settingValues: [String: SourceSettingValue] = [:]
    @State private var isSubmittingAuth = false
    private typealias SourceDetailFocusID = TVRowFocusItem<SourceDetailFocusRow>
    @FocusState private var focusedItem: SourceDetailFocusID?

    private var items: [SourceSettingItem] {
        viewModel.settingsItems(for: source)
    }

    private var authState: AccountAuthState {
        viewModel.authStates[source.key] ?? .loggedOut
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32) {
                if source.account != nil {
                    accountSection
                }

                proxyPolicySection

                settingsItemsSection
            }
            .padding(.vertical, TVLayout.verticalPadding)
            .padding(.horizontal, TVLayout.horizontalPadding)
        }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: source.key) {
            await viewModel.refreshDynamicSettings(for: source.key)
            await loadAllSettingValues()
        }
        .tvRowFocusNavigation(
            focus: $focusedItem,
            orderedRows: orderedDetailRows,
            snapToFirstRowOnExternalEntry: true,
            isItemFocusable: isDetailItemFocusable(_:),
            preferredItem: preferredDetailItem(for:)
        )
    }

    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("账号管理")
                .font(.title3.weight(.bold))

            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(authStateDescription)
                        .font(.headline)
                    Spacer()
                    if authState.isLoggedIn && source.account?.supportsLogout == true {
                        Button(role: .destructive) {
                            Task { await viewModel.logoutSource(key: source.key) }
                        } label: {
                            Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                        .buttonStyle(TVPillButtonStyle(tint: .red))
                        .focused($focusedItem, equals: SourceDetailFocusID(row: .accountLogout, index: 0, id: "logout"))
                    }
                }
                .tvFullWidthFocusSection()

                if !authState.isLoggedIn, let account = source.account {
                    let methods = account.supportedLoginMethods

                    if methods.contains(.password) {
                        VStack(alignment: .leading, spacing: 14) {
                            TextField("账号 / 邮箱", text: $usernameInput)
                                .frame(maxWidth: 640)
                                .focused($focusedItem, equals: SourceDetailFocusID(row: .passwordUsername, index: 0, id: "user"))
                                .tvFullWidthFocusSection()
                            SecureField("密码", text: $passwordInput)
                                .frame(maxWidth: 640)
                                .focused($focusedItem, equals: SourceDetailFocusID(row: .passwordSecret, index: 0, id: "pass"))
                                .tvFullWidthFocusSection()
                            Button(isSubmittingAuth ? "登录中…" : "账号密码登录") {
                                Task {
                                    isSubmittingAuth = true
                                    let ok = await viewModel.loginWithPassword(
                                        sourceKey: source.key,
                                        username: usernameInput,
                                        password: passwordInput
                                    )
                                    isSubmittingAuth = false
                                    if ok { passwordInput = "" }
                                }
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: true))
                            .focused($focusedItem, equals: SourceDetailFocusID(row: .passwordSubmit, index: 0, id: "pass-submit"))
                            .disabled(isSubmittingAuth)
                            .tvFullWidthFocusSection()
                        }
                    }

                    if methods.contains(.cookies), let fields = account.cookieFields, !fields.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(Array(fields.enumerated()), id: \.element) { fIdx, field in
                                TextField(
                                    field,
                                    text: Binding(
                                        get: { cookieInputs[field] ?? "" },
                                        set: { cookieInputs[field] = $0 }
                                    )
                                )
                                .frame(maxWidth: 680)
                                .focused($focusedItem, equals: SourceDetailFocusID(row: .cookieField(fIdx), index: 0, id: field))
                                .tvFullWidthFocusSection()
                            }
                            Button(isSubmittingAuth ? "验证中…" : "验证 Cookie 登录") {
                                Task {
                                    isSubmittingAuth = true
                                    let values = fields.map { cookieInputs[$0] ?? "" }
                                    let ok = await viewModel.validateCookies(sourceKey: source.key, values: values)
                                    isSubmittingAuth = false
                                    if ok { cookieInputs = [:] }
                                }
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: true))
                            .focused($focusedItem, equals: SourceDetailFocusID(row: .cookieSubmit, index: 0, id: "cookie-submit"))
                            .disabled(isSubmittingAuth)
                            .tvFullWidthFocusSection()
                        }
                    }

                    if methods.contains(.webviewCompanion) || methods.isEmpty {
                        Button {
                            Task {
                                await appViewModel.presentLANCompanion(forSourceKey: source.key)
                            }
                        } label: {
                            Label("打开局域网手机扫码导入 Cookie", systemImage: "qrcode")
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: true))
                        .focused($focusedItem, equals: SourceDetailFocusID(row: .qrLogin, index: 0, id: "qr-login"))
                        .tvFullWidthFocusSection()
                    }
                }
            }
            .padding(28)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private var authStateDescription: String {
        switch authState {
        case .loggedOut:
            return "当前状态：未登录"
        case .loggedInWithPassword(let username):
            return "已登录账号：\(username)"
        case .loggedInWithCookies:
            return "已登录（Cookie 凭据）"
        case .loggedInWithWebviewSession:
            return "已登录（局域网扫码导入 Session）"
        }
    }

    private var proxyPolicySection: some View {
        let isProxied = viewModel.proxyPolicy(for: source.key) == .proxied

        return VStack(alignment: .leading, spacing: 18) {
            Text("网络代理策略")
                .font(.title3.weight(.bold))

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("单独使用代理")
                            .font(.headline)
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
                    ), label: "单独使用代理")
                    .focused($focusedItem, equals: SourceDetailFocusID(row: .proxyPolicy, index: 0, id: "proxy-toggle"))
                }
                .tvFullWidthFocusSection()

                if appViewModel.showHelperCaptions {
                    Text(viewModel.proxyConfig.isValidEndpoint
                        ? "开启则强制使用代理（优先级高于全局代理设置）；关闭则跟随「设置 → 代理设置」全局开关（\(viewModel.proxyConfig.summaryText)）。"
                        : "开启后需在「设置 → 代理设置」填写有效服务器地址与端口；关闭则跟随全局。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(28)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private var settingsItemsSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("源参数设置")
                .font(.title3.weight(.bold))

            if items.isEmpty {
                Text("该漫画源未声明可配置参数。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
            } else {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        settingRow(item, rowIndex: idx)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func settingRow(_ item: SourceSettingItem, rowIndex: Int) -> some View {
        let title = source.localizedString(item.title, localeIdentifier: Locale.current.identifier)
        let currentValue = settingValues[item.key] ?? item.defaultValue

        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)

            switch item.type {
            case .switch:
                switchSettingRow(item, rowIndex: rowIndex, currentValue: currentValue)
            case .select:
                let selectedVal = currentValue?.stringValue ?? item.options.first?.value ?? ""
                selectSettingRow(item, rowIndex: rowIndex, selectedVal: selectedVal)
            case .input:
                inputSettingRow(item, rowIndex: rowIndex, title: title)
            case .callback:
                callbackSettingRow(item, rowIndex: rowIndex)
            }
        }
        .padding(24)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
        .tvFullWidthFocusSection()
    }

    private func switchSettingRow(
        _ item: SourceSettingItem,
        rowIndex: Int,
        currentValue: SourceSettingValue?
    ) -> some View {
        let boolVal = currentValue?.boolValue ?? false
        return HStack {
            Spacer()

            TVKnobSwitch(isOn: Binding(
                get: { boolVal },
                set: { newValue in
                    let wrapped = SourceSettingValue.bool(newValue)
                    settingValues[item.key] = wrapped
                    Task {
                        await viewModel.updateSetting(wrapped, forKey: item.key, sourceKey: source.key)
                        await loadAllSettingValues()
                    }
                }
            ), label: item.title)
            .focused($focusedItem, equals: SourceDetailFocusID(row: .settingItem(rowIndex), index: 0, id: item.key))
        }
    }

    private func selectSettingRow(
        _ item: SourceSettingItem,
        rowIndex: Int,
        selectedVal: String
    ) -> some View {
        let options = Array(item.options.enumerated())
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    Color.clear
                        .frame(width: 14, height: 1)
                        .id("select-leading-\(rowIndex)")

                    HStack(spacing: 14) {
                        ForEach(options, id: \.offset) { optIdx, option in
                            let optText = source.localizedString(option.text, localeIdentifier: Locale.current.identifier)
                            let focusVal = SourceDetailFocusID(row: .settingItem(rowIndex), index: optIdx, id: option.value)
                            Button(optText) {
                                let wrapped = SourceSettingValue.string(option.value)
                                settingValues[item.key] = wrapped
                                Task {
                                    await viewModel.updateSetting(wrapped, forKey: item.key, sourceKey: source.key)
                                    await loadAllSettingValues()
                                }
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: selectedVal == option.value))
                            .focused($focusedItem, equals: focusVal)
                            .id(focusVal)
                        }
                    }

                    Color.clear
                        .frame(width: 14, height: 1)
                }
                .padding(.vertical, 10)
            }
            .padding(.horizontal, -14)
            .onChange(of: focusedItem) { _, newValue in
                if let newValue, newValue.row == .settingItem(rowIndex) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if newValue.index == 0 {
                            proxy.scrollTo("select-leading-\(rowIndex)", anchor: .leading)
                        } else {
                            proxy.scrollTo(newValue, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func inputSettingRow(
        _ item: SourceSettingItem,
        rowIndex: Int,
        title: String
    ) -> some View {
        HStack(spacing: 16) {
            TextField(
                title,
                text: Binding(
                    get: { settingValues[item.key]?.stringValue ?? item.defaultValue?.stringValue ?? "" },
                    set: { settingValues[item.key] = .string($0) }
                )
            )
            .focused($focusedItem, equals: SourceDetailFocusID(row: .settingItem(rowIndex), index: 0, id: "input-\(item.key)"))

            Button("保存") {
                let valueToSave = settingValues[item.key] ?? .string("")
                Task {
                    await viewModel.updateSetting(valueToSave, forKey: item.key, sourceKey: source.key)
                    await loadAllSettingValues()
                }
            }
            .buttonStyle(TVPillButtonStyle(isSelected: true))
            .focused($focusedItem, equals: SourceDetailFocusID(row: .settingItem(rowIndex), index: 1, id: "save-\(item.key)"))
        }
    }

    private func callbackSettingRow(_ item: SourceSettingItem, rowIndex: Int) -> some View {
        let buttonTitle = source.localizedString(
            item.buttonText ?? item.title,
            localeIdentifier: Locale.current.identifier
        )
        return Button(buttonTitle) {
            Task {
                await viewModel.invokeSettingCallback(forKey: item.key, sourceKey: source.key)
                await loadAllSettingValues()
            }
        }
        .buttonStyle(TVPillButtonStyle(isSelected: true))
        .focused($focusedItem, equals: SourceDetailFocusID(row: .settingItem(rowIndex), index: 0, id: "cb-\(item.key)"))
    }

    private var orderedDetailRows: [SourceDetailFocusRow] {
        var rows: [SourceDetailFocusRow] = []
        if source.account != nil {
            if authState.isLoggedIn && source.account?.supportsLogout == true {
                rows.append(.accountLogout)
            } else if !authState.isLoggedIn, let account = source.account {
                let methods = account.supportedLoginMethods
                if methods.contains(.password) {
                    rows.append(contentsOf: [.passwordUsername, .passwordSecret, .passwordSubmit])
                }
                if methods.contains(.cookies), let fields = account.cookieFields, !fields.isEmpty {
                    rows.append(contentsOf: fields.indices.map { .cookieField($0) })
                    rows.append(.cookieSubmit)
                }
                if methods.contains(.webviewCompanion) || methods.isEmpty {
                    rows.append(.qrLogin)
                }
            }
        }
        rows.append(.proxyPolicy)
        rows.append(contentsOf: items.indices.map { .settingItem($0) })
        return rows
    }

    private func preferredDetailItem(for row: SourceDetailFocusRow) -> SourceDetailFocusID? {
        switch row {
        case .accountLogout:
            return SourceDetailFocusID(row: .accountLogout, index: 0, id: "logout")
        case .passwordUsername:
            return SourceDetailFocusID(row: .passwordUsername, index: 0, id: "user")
        case .passwordSecret:
            return SourceDetailFocusID(row: .passwordSecret, index: 0, id: "pass")
        case .passwordSubmit:
            return SourceDetailFocusID(row: .passwordSubmit, index: 0, id: "pass-submit")
        case .cookieField(let idx):
            guard let fields = source.account?.cookieFields, fields.indices.contains(idx) else { return nil }
            return SourceDetailFocusID(row: .cookieField(idx), index: 0, id: fields[idx])
        case .cookieSubmit:
            return SourceDetailFocusID(row: .cookieSubmit, index: 0, id: "cookie-submit")
        case .qrLogin:
            return SourceDetailFocusID(row: .qrLogin, index: 0, id: "qr-login")
        case .proxyPolicy:
            return SourceDetailFocusID(row: .proxyPolicy, index: 0, id: "proxy-toggle")
        case .settingItem(let idx):
            guard items.indices.contains(idx) else { return nil }
            let item = items[idx]
            switch item.type {
            case .switch:
                return SourceDetailFocusID(row: .settingItem(idx), index: 0, id: item.key)
            case .select:
                guard !item.options.isEmpty else { return nil }
                let selectedVal = (settingValues[item.key] ?? item.defaultValue)?.stringValue
                    ?? item.options[0].value
                if let optIdx = item.options.firstIndex(where: { $0.value == selectedVal }) {
                    return SourceDetailFocusID(row: .settingItem(idx), index: optIdx, id: item.options[optIdx].value)
                }
                return SourceDetailFocusID(row: .settingItem(idx), index: 0, id: item.options[0].value)
            case .input:
                return SourceDetailFocusID(row: .settingItem(idx), index: 0, id: "input-\(item.key)")
            case .callback:
                return SourceDetailFocusID(row: .settingItem(idx), index: 0, id: "cb-\(item.key)")
            }
        }
    }

    /// 上次聚焦项在本页是否仍存在且可聚焦：提交登录时按钮会 disabled，
    /// 设置项/登录方式变化后同一行索引下的 key 也可能改变，恢复前按 `item.id` 校验。
    private func isDetailItemFocusable(_ item: SourceDetailFocusID) -> Bool {
        switch item.row {
        case .accountLogout:
            return item.id == "logout" && item.index == 0
        case .passwordUsername:
            return item.id == "user" && item.index == 0
        case .passwordSecret:
            return item.id == "pass" && item.index == 0
        case .passwordSubmit:
            return item.id == "pass-submit" && item.index == 0 && !isSubmittingAuth
        case .cookieField(let idx):
            guard let fields = source.account?.cookieFields, fields.indices.contains(idx) else { return false }
            return item.index == 0 && item.id == fields[idx]
        case .cookieSubmit:
            return item.id == "cookie-submit" && item.index == 0 && !isSubmittingAuth
        case .qrLogin:
            return item.id == "qr-login" && item.index == 0
        case .proxyPolicy:
            return item.id == "proxy-toggle" && item.index == 0
        case .settingItem(let idx):
            guard items.indices.contains(idx) else { return false }
            let setting = items[idx]
            switch setting.type {
            case .switch:
                return item.id == setting.key && item.index == 0
            case .select:
                return setting.options.indices.contains(item.index)
                    && setting.options[item.index].value == item.id
            case .input:
                return (item.id == "input-\(setting.key)" && item.index == 0)
                    || (item.id == "save-\(setting.key)" && item.index == 1)
            case .callback:
                return item.id == "cb-\(setting.key)" && item.index == 0
            }
        }
    }

    private func loadAllSettingValues() async {
        for item in items {
            if let value = await viewModel.settingValue(forKey: item.key, sourceKey: source.key) {
                settingValues[item.key] = value
            }
        }
    }
}
