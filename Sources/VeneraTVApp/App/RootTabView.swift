import SwiftUI
import VeneraCore

@MainActor
@Observable
final class TVTabBarNavigator {
    @ObservationIgnored var onReturnToTabBar: (() -> Void)?

    func returnToTabBar() {
        onReturnToTabBar?()
    }
}

/// Top-level tvOS 5-tab navigation shell (`发现` / `搜索` / `书架` / `历史` / `设置`).
/// Uses a persistent frosted-glass top TabBar above the kept-alive tab `NavigationStack`s so
/// swiping up from row 0 on any screen (including Settings split-view and pushed detail pages)
/// reliably reaches the TabBar without tvOS `TabView` hiding or freezing it.
struct RootTabView: View {
    @Bindable var appViewModel: AppViewModel
    @State private var readerPresenter = ReaderPresenter()
    @State private var isClosingReader = false
    @State private var tabBarNavigator = TVTabBarNavigator()
    @Namespace private var tabBarFocusScope
    @FocusState private var focusedTab: AppTab?
    @State private var suppressNextTabFocusSwitch = false

    private var hasBlockingGlobalOverlay: Bool {
        appViewModel.isLANCompanionPresented
            || appViewModel.activeDialog != nil
            || appViewModel.alertErrorMessage != nil
            || readerPresenter.activeTarget != nil
    }

    private func returnFocusToTabBar() {
        guard !hasBlockingGlobalOverlay, focusedTab == nil else { return }
        suppressNextTabFocusSwitch = true
        focusedTab = appViewModel.selectedTab
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                topTabBar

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
            }
            .environment(readerPresenter)
            .environment(appViewModel)
            .environment(appViewModel.settingsViewModel)
            .environment(appViewModel.favoriteStatusStore)
            .environment(appViewModel.metadataEnricher)
            .environment(tabBarNavigator)
            .onAppear {
                tabBarNavigator.onReturnToTabBar = returnFocusToTabBar
            }

            if let toast = appViewModel.toastMessage {
                ToastBannerView(message: toast)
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
                .padding(.bottom, 120)
                .allowsHitTesting(false)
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

    private var topTabBar: some View {
        HStack(spacing: 10) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                let meta = tabMeta(for: tab)
                let isSelected = appViewModel.selectedTab == tab
                Button {
                    appViewModel.selectedTab = tab
                } label: {
                    Label(meta.title, systemImage: meta.systemImage)
                }
                .buttonStyle(TVTabBarItemButtonStyle(isSelected: isSelected))
                .focused($focusedTab, equals: tab)
                .prefersDefaultFocus(isSelected, in: tabBarFocusScope)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(.white.opacity(0.16), lineWidth: 1)
        )
        .padding(.horizontal, 24)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .focusSection()
        .focusScope(tabBarFocusScope)
        .defaultFocus($focusedTab, appViewModel.selectedTab)
        .onChange(of: focusedTab) { oldTab, newTab in
            if suppressNextTabFocusSwitch {
                suppressNextTabFocusSwitch = false
                return
            }
            guard let newTab else { return }
            if oldTab == nil {
                // Focus entered the TabBar from tab content below (e.g. Up-swipe).
                // Never switch tabs on vertical entry; keep focus aligned with the current active tab.
                let targetTab = appViewModel.selectedTab
                if newTab != targetTab {
                    suppressNextTabFocusSwitch = true
                    Task { @MainActor in
                        await Task.yield()
                        if focusedTab != nil && focusedTab != targetTab {
                            focusedTab = targetTab
                        } else {
                            suppressNextTabFocusSwitch = false
                        }
                    }
                }
                return
            }
            // Sliding horizontally inside the TabBar switches tabs immediately without clicking.
            if appViewModel.selectedTab != newTab {
                appViewModel.selectedTab = newTab
            }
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

    private func tabMeta(for tab: AppTab) -> (title: String, systemImage: String) {
        switch tab {
        case .discover: return ("发现", "safari")
        case .search: return ("搜索", "magnifyingglass")
        case .bookshelf: return ("书架", "books.vertical")
        case .history: return ("历史", "clock")
        case .settings: return ("设置", "gearshape")
        }
    }
}

private struct TVTabBarItemButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(isSelected ? .semibold : .medium))
            .foregroundStyle(isFocused ? Color.black : (isSelected ? Color.white : Color.white.opacity(0.76)))
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
            .background {
                if isFocused {
                    Capsule().fill(Color.white)
                } else if isSelected {
                    Capsule().fill(Color.white.opacity(0.22))
                } else {
                    Capsule().fill(Color.clear)
                }
            }
            .overlay(
                Capsule()
                    .strokeBorder(
                        isFocused ? Color.clear : (isSelected ? Color.white.opacity(0.32) : Color.clear),
                        lineWidth: 1
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.96 : (isFocused ? 1.06 : 1.0))
            .shadow(color: isFocused ? .white.opacity(0.22) : .clear, radius: 10, y: 4)
            .focusEffectDisabled()
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isFocused)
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
