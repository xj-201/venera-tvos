import SwiftUI
import VeneraCore

/// Manages installed `.js` comic sources: URL import, LAN upload entry, enable/disable,
/// reload, delete, and navigation into per-source settings & account login.
struct SourceManagementView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SettingsViewModel
    let onOpenSourceDetail: (String) -> Void

    @State private var importURLString = ""
    @State private var pendingDeleteSource: ComicSourceDescriptor?
    @State private var isSourceOrderPresented = false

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
                    TVEmptyStateView(
                        systemImage: "puzzlepiece.extension",
                        title: "尚未安装漫画源",
                        message: "点击「拉取官方源库」直接安装，或使用「扫码上传 .js」从手机导入漫画源。",
                        actionTitle: "拉取官方源库"
                    ) {
                        Task { await viewModel.fetchSourceIndex() }
                    }
                } else if !viewModel.sources.isEmpty {
                    sourcesListSection
                }
            }
            .padding(.vertical, TVLayout.verticalPadding)
            .padding(.horizontal, TVLayout.horizontalPadding)
        }
        .toolbar(.hidden, for: .navigationBar)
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
                set: { if !$0 { pendingDeleteSource = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                pendingDeleteSource = nil
            }
            Button("删除", role: .destructive) {
                if let target = pendingDeleteSource {
                    pendingDeleteSource = nil
                    Task { await viewModel.deleteSource(key: target.key) }
                }
            }
        } message: {
            Text("将移除「\(pendingDeleteSource?.name ?? "")」及其本地凭据与设置数据。")
        }
    }

    private var importHeaderSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("导入与重载")
                .font(.headline)
                .foregroundStyle(.secondary)

            HStack(spacing: 18) {
                TextField("输入 .js 漫画源或 index.json URL", text: $importURLString)
                    .submitLabel(.done)
                    .onSubmit {
                        Task {
                            let ok = await viewModel.importSource(fromURL: importURLString)
                            if ok { importURLString = "" }
                        }
                    }

                Button(viewModel.isImportingSource ? "导入中…" : "URL 导入") {
                    Task {
                        let ok = await viewModel.importSource(fromURL: importURLString)
                        if ok { importURLString = "" }
                    }
                }
                .buttonStyle(TVPillButtonStyle(isSelected: true))
                .disabled(viewModel.isImportingSource || importURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    Task { await viewModel.fetchSourceIndex() }
                } label: {
                    Label(viewModel.isLoadingIndex ? "拉取中…" : "官方源库", systemImage: "tray.and.arrow.down")
                }
                .buttonStyle(TVPillButtonStyle())
                .disabled(viewModel.isLoadingIndex)

                Button {
                    Task { await appViewModel.presentLANCompanion() }
                } label: {
                    Label("扫码上传 .js", systemImage: "qrcode")
                }
                .buttonStyle(TVPillButtonStyle())

                Button {
                    Task { await viewModel.reloadSources() }
                } label: {
                    Label(viewModel.isReloadingSources ? "重载中…" : "全部重载", systemImage: "arrow.clockwise")
                }
                .buttonStyle(TVPillButtonStyle())
                .disabled(viewModel.isReloadingSources)

                if viewModel.sources.count > 1 {
                    Button {
                        isSourceOrderPresented = true
                    } label: {
                        Label("源排序", systemImage: "arrow.up.arrow.down")
                    }
                    .buttonStyle(TVPillButtonStyle())
                }
            }
        }
        .padding(24)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
        .focusSection()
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
            }

            LazyVStack(spacing: 14) {
                ForEach(viewModel.indexEntries) { entry in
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
                        .disabled(viewModel.isImportingSource)
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
        .padding(24)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 20))
        .focusSection()
    }

    private var sourcesListSection: some View {
        LazyVStack(spacing: 18) {
            ForEach(viewModel.sources) { source in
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

                    Button(role: .destructive) {
                        pendingDeleteSource = source
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(TVPillButtonStyle(tint: .red))
                }
            }
        }
        .focusSection()
    }

    private func capabilitySummary(for source: ComicSourceDescriptor) -> String {
        var tags: [String] = ["key: \(source.key)"]
        if source.supportsExplore { tags.append("发现") }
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
                    }
                }

                if !authState.isLoggedIn, let account = source.account {
                    let methods = account.supportedLoginMethods

                    if methods.contains(.password) {
                        VStack(alignment: .leading, spacing: 14) {
                            TextField("账号 / 邮箱", text: $usernameInput)
                                .frame(maxWidth: 640)
                            SecureField("密码", text: $passwordInput)
                                .frame(maxWidth: 640)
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
                            .disabled(isSubmittingAuth)
                        }
                    }

                    if methods.contains(.cookies), let fields = account.cookieFields, !fields.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(fields, id: \.self) { field in
                                TextField(
                                    field,
                                    text: Binding(
                                        get: { cookieInputs[field] ?? "" },
                                        set: { cookieInputs[field] = $0 }
                                    )
                                )
                                .frame(maxWidth: 680)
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
                            .disabled(isSubmittingAuth)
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
                    }
                }
            }
            .padding(28)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
        }
        .focusSection()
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
                    ForEach(items) { item in
                        settingRow(item)
                    }
                }
            }
        }
        .focusSection()
    }

    @ViewBuilder
    private func settingRow(_ item: SourceSettingItem) -> some View {
        let title = source.localizedString(item.title, localeIdentifier: Locale.current.identifier)
        let currentValue = settingValues[item.key] ?? item.defaultValue

        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)

            switch item.type {
            case .switch:
                let boolVal = currentValue?.boolValue ?? false
                Toggle(
                    boolVal ? "已开启" : "已关闭",
                    isOn: Binding(
                        get: { boolVal },
                        set: { newValue in
                            let wrapped = SourceSettingValue.bool(newValue)
                            settingValues[item.key] = wrapped
                            Task {
                                await viewModel.updateSetting(wrapped, forKey: item.key, sourceKey: source.key)
                                await loadAllSettingValues()
                            }
                        }
                    )
                )

            case .select:
                let selectedVal = currentValue?.stringValue ?? item.options.first?.value ?? ""
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 14) {
                        ForEach(item.options) { option in
                            let optText = source.localizedString(option.text, localeIdentifier: Locale.current.identifier)
                            Button(optText) {
                                let wrapped = SourceSettingValue.string(option.value)
                                settingValues[item.key] = wrapped
                                Task {
                                    await viewModel.updateSetting(wrapped, forKey: item.key, sourceKey: source.key)
                                    await loadAllSettingValues()
                                }
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: selectedVal == option.value))
                        }
                    }
                    .padding(.vertical, 4)
                }

            case .input:
                HStack(spacing: 16) {
                    TextField(
                        title,
                        text: Binding(
                            get: { settingValues[item.key]?.stringValue ?? item.defaultValue?.stringValue ?? "" },
                            set: { settingValues[item.key] = .string($0) }
                        )
                    )
                    Button("保存") {
                        let valueToSave = settingValues[item.key] ?? .string("")
                        Task {
                            await viewModel.updateSetting(valueToSave, forKey: item.key, sourceKey: source.key)
                            await loadAllSettingValues()
                        }
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: true))
                }

            case .callback:
                let buttonTitle = source.localizedString(
                    item.buttonText ?? item.title,
                    localeIdentifier: Locale.current.identifier
                )
                Button(buttonTitle) {
                    Task {
                        await viewModel.invokeSettingCallback(forKey: item.key, sourceKey: source.key)
                        await loadAllSettingValues()
                    }
                }
                .buttonStyle(TVPillButtonStyle(isSelected: true))
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
    }

    private func loadAllSettingValues() async {
        for item in items {
            if let value = await viewModel.settingValue(forKey: item.key, sourceKey: source.key) {
                settingValues[item.key] = value
            }
        }
    }
}
