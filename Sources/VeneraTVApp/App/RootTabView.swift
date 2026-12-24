import SwiftUI
import VeneraCore

/// Top-level tvOS navigation shell (`推荐` / `聚合搜索` / `书架` / `历史` / `设置`).
///
/// 导航形态：tvOS 18 原生 `TabView` + `.sidebarAdaptable`。
/// 侧栏的折叠、胶囊展示与返回键唤出均由系统按官方设定管理。
struct RootTabView: View {
    @Bindable var appViewModel: AppViewModel
    @State private var readerPresenter = ReaderPresenter()
    @State private var isClosingReader = false

    var body: some View {
        ZStack {
            TabView(selection: $appViewModel.selectedTab) {
                Tab("推荐", systemImage: "sparkles", value: AppTab.discover) {
                    DiscoverView(
                        appViewModel: appViewModel,
                        viewModel: appViewModel.discoverViewModel
                    )
                }

                Tab("聚合搜索", systemImage: "magnifyingglass", value: AppTab.search) {
                    AggregatedSearchView(
                        appViewModel: appViewModel,
                        viewModel: appViewModel.searchViewModel
                    )
                }

                Tab("书架", systemImage: "books.vertical", value: AppTab.bookshelf) {
                    SourceBookshelfView(
                        appViewModel: appViewModel,
                        viewModel: appViewModel.bookshelfViewModel
                    )
                }

                Tab("历史", systemImage: "clock", value: AppTab.history) {
                    HistoryView(
                        appViewModel: appViewModel,
                        viewModel: appViewModel.historyViewModel
                    )
                }

                Tab("设置", systemImage: "gearshape", value: AppTab.settings) {
                    SettingsView(
                        appViewModel: appViewModel,
                        viewModel: appViewModel.settingsViewModel
                    )
                }
            }
            .tabViewStyle(.sidebarAdaptable)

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
        .fullScreenCover(isPresented: Binding(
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
            .background(Color.black.ignoresSafeArea())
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
