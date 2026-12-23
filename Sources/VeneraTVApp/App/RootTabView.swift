import SwiftUI
import VeneraCore

/// Top-level tvOS navigation shell (`推荐` / `聚合搜索` / `书架` / `历史` / `设置`).
///
/// 导航形态：**左侧唤出侧栏**（覆盖层），没有顶部 TabBar、没有悬浮胶囊。
/// 侧栏只能通过遥控器 Menu / 返回键唤出；`☰` 图标入口已移除。
/// 侧栏是覆盖层，不改变内容宽度（`TVLayout.usableContentWidth` 仍为 1644）。
struct RootTabView: View {
    @Bindable var appViewModel: AppViewModel
    @State private var readerPresenter = ReaderPresenter()
    @State private var isClosingReader = false
    @State private var sidebarNavigator = TVSidebarNavigator()
    @Namespace private var contentFocusScope
    @Environment(\.resetFocus) private var resetFocus

    private var hasBlockingGlobalOverlay: Bool {
        appViewModel.isLANCompanionPresented
            || appViewModel.activeDialog != nil
            || appViewModel.alertErrorMessage != nil
            || readerPresenter.activeTarget != nil
    }

    /// 关闭侧栏后把焦点还给内容区（回到当前标签的首选入口）。
    /// 延迟一个 tick：侧栏关闭与内容解禁同帧发生，立即 resetFocus 会被禁用态吞掉。
    private func restoreContentFocus() {
        Task { @MainActor in
            await Task.yield()
            guard !sidebarNavigator.isPresented else { return }
            resetFocus(in: contentFocusScope)
        }
    }

    var body: some View {
        ZStack(alignment: .leading) {
            ZStack {
                tabContainer(for: .discover) {
                    DiscoverView(
                        appViewModel: appViewModel,
                        viewModel: appViewModel.discoverViewModel
                    )
                }

                tabContainer(for: .search) {
                    AggregatedSearchView(
                        appViewModel: appViewModel,
                        viewModel: appViewModel.searchViewModel
                    )
                }

                tabContainer(for: .bookshelf) {
                    SourceBookshelfView(
                        appViewModel: appViewModel,
                        viewModel: appViewModel.bookshelfViewModel
                    )
                }

                tabContainer(for: .history) {
                    HistoryView(
                        appViewModel: appViewModel,
                        viewModel: appViewModel.historyViewModel
                    )
                }

                tabContainer(for: .settings) {
                    SettingsView(
                        appViewModel: appViewModel,
                        viewModel: appViewModel.settingsViewModel
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .focusSection()
            .focusScope(contentFocusScope)
            .disabled(sidebarNavigator.isPresented)
            .accessibilityHidden(sidebarNavigator.isPresented)

            if sidebarNavigator.isPresented {
                Color.black.opacity(0.55)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .zIndex(9)

                TVSidebarPanel(appViewModel: appViewModel)
                    .environment(sidebarNavigator)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .zIndex(10)
            }

            if let toast = appViewModel.toastMessage {
                ToastBannerView(message: toast)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 60)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .task(id: toast) {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        if appViewModel.toastMessage == toast {
                            withAnimation {
                                appViewModel.dismissToast()
                            }
                        }
                    }
                    .zIndex(20)
            }

            if appViewModel.activeJSLoadingCount > 0 {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("正在处理插件请求…")
                        .font(.callout)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
                .background(.ultraThinMaterial, in: Capsule())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 120)
                .allowsHitTesting(false)
                .zIndex(20)
            }
        }
        .environment(readerPresenter)
        .environment(appViewModel)
        .environment(appViewModel.settingsViewModel)
        .environment(appViewModel.favoriteStatusStore)
        .environment(appViewModel.metadataEnricher)
        .environment(sidebarNavigator)
        .onAppear {
            sidebarNavigator.canPresent = { !hasBlockingGlobalOverlay }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: sidebarNavigator.isPresented)
        .onChange(of: sidebarNavigator.isPresented) { _, isPresented in
            if !isPresented {
                restoreContentFocus()
            }
        }
        .sheet(isPresented: Binding(
            get: { appViewModel.isLANCompanionPresented },
            set: { isPresented in
                if !isPresented {
                    Task { await appViewModel.dismissLANCompanion() }
                }
            }
        )) {
            LANCompanionView(
                appViewModel: appViewModel,
                viewModel: appViewModel.settingsViewModel
            )
        }
        .sheet(item: $appViewModel.activeDialog) { prompt in
            JSDialogPromptView(prompt: prompt)
        }
        .fullScreenCover(item: $readerPresenter.activeTarget) { target in
            OnlineReaderView(
                viewModel: target.viewModel,
                appViewModel: appViewModel,
                initialChapterNumber: target.initialChapterNumber,
                initialPageNumber: target.initialPageNumber,
                initialGroupNumber: target.initialGroupNumber,
                onClose: {
                    guard !isClosingReader else { return }
                    isClosingReader = true
                    let callback = target.onDismiss
                    let readerViewModel = target.viewModel
                    let presenter = readerPresenter
                    let historyViewModel = appViewModel.historyViewModel
                    Task { @MainActor in
                        // Flush the latest chapter/page first: dismissing before the write
                        // used to let the history reload and detail callback read stale progress.
                        await readerViewModel.cleanupOnDisappear()
                        presenter.dismiss()
                        await historyViewModel.load()
                        await callback?()
                        isClosingReader = false
                    }
                }
            )
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { appViewModel.alertErrorMessage != nil },
                set: { if !$0 { appViewModel.dismissError() } }
            )
        ) {
            Button("确定", role: .cancel) {
                appViewModel.dismissError()
            }
        } message: {
            Text(appViewModel.alertErrorMessage ?? "")
        }
    }

    @ViewBuilder
    private func tabContainer<Content: View>(
        for tab: AppTab,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let isSelected = appViewModel.selectedTab == tab
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(isSelected ? 1 : 0)
            .allowsHitTesting(isSelected)
            .disabled(!isSelected)
            .accessibilityHidden(!isSelected)
            .zIndex(isSelected ? 1 : 0)
            .transaction { $0.animation = nil }
    }
}

private struct ToastBannerView: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.callout.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
            .background(.black.opacity(0.85), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(.white.opacity(0.2), lineWidth: 1)
            )
            .shadow(radius: 16)
    }
}
