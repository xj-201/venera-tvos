import SwiftUI
import VeneraCore

/// Top-level tvOS 5-tab navigation shell (`发现` / `搜索` / `书架` / `历史` / `设置`).
struct RootTabView: View {
    @Bindable var appViewModel: AppViewModel
    @State private var readerPresenter = ReaderPresenter()

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $appViewModel.selectedTab) {
                DiscoverView(
                    appViewModel: appViewModel,
                    viewModel: appViewModel.discoverViewModel
                )
                .tabItem {
                    Label("发现", systemImage: "safari")
                }
                .tag(AppTab.discover)

                AggregatedSearchView(
                    appViewModel: appViewModel,
                    viewModel: appViewModel.searchViewModel
                )
                .tabItem {
                    Label("搜索", systemImage: "magnifyingglass")
                }
                .tag(AppTab.search)

                SourceBookshelfView(
                    appViewModel: appViewModel,
                    viewModel: appViewModel.bookshelfViewModel
                )
                .tabItem {
                    Label("书架", systemImage: "books.vertical")
                }
                .tag(AppTab.bookshelf)

                HistoryView(
                    appViewModel: appViewModel,
                    viewModel: appViewModel.historyViewModel
                )
                .tabItem {
                    Label("历史", systemImage: "clock")
                }
                .tag(AppTab.history)

                SettingsView(
                    appViewModel: appViewModel,
                    viewModel: appViewModel.settingsViewModel
                )
                .tabItem {
                    Label("设置", systemImage: "gearshape")
                }
                .tag(AppTab.settings)
            }
            .environment(readerPresenter)
            .environment(appViewModel)
            .environment(appViewModel.settingsViewModel)
            .environment(appViewModel.favoriteStatusStore)
            .environment(appViewModel.metadataEnricher)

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
                    let callback = target.onDismiss
                    readerPresenter.dismiss()
                    Task {
                        await appViewModel.historyViewModel.load()
                        await callback?()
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
