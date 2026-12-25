import SwiftUI
import VeneraCore

/// Navigation route pushing `ComicDetailView` within any tab's `NavigationStack`.
struct ComicRoute: Identifiable, Hashable, Sendable {
    var id: String { "\(sourceKey)@\(comicId)" }
    let comicId: String
    let sourceKey: String
    let initialComic: Comic?

    init(comic: Comic) {
        self.comicId = comic.id
        self.sourceKey = comic.sourceKey
        self.initialComic = comic
    }

    init(comicId: String, sourceKey: String, initialComic: Comic? = nil) {
        self.comicId = comicId
        self.sourceKey = sourceKey
        self.initialComic = initialComic
    }
}

/// Navigation route pushing an in-place aggregated search page (e.g. from a comic tag tap)
/// so Siri Remote Back returns layer by layer back to the originating `ComicDetailView`.
struct TagSearchRoute: Identifiable, Hashable, Sendable {
    let id: UUID
    let keyword: String

    init(id: UUID = UUID(), keyword: String) {
        self.id = id
        self.keyword = keyword
    }
}

/// Navigation route drilling down to a single source's paginated search results within a `TagSearchRoute`.
struct TagDrilldownRoute: Identifiable, Hashable, Sendable {
    var id: String { "\(sessionId.uuidString)#\(sourceKey)" }
    let sessionId: UUID
    let sourceKey: String
    let keyword: String
}

/// Payload launching the full-screen `OnlineReaderView` from comic details or reading history.
@MainActor
struct ReaderLaunchTarget: Identifiable {
    let id = UUID()
    let viewModel: ReaderViewModel
    let initialChapterNumber: Int
    let initialPageNumber: Int
    let initialGroupNumber: Int?
    let onDismiss: (@MainActor () async -> Void)?

    init(
        viewModel: ReaderViewModel,
        initialChapterNumber: Int = 1,
        initialPageNumber: Int = 1,
        initialGroupNumber: Int? = nil,
        onDismiss: (@MainActor () async -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.initialChapterNumber = initialChapterNumber
        self.initialPageNumber = initialPageNumber
        self.initialGroupNumber = initialGroupNumber
        self.onDismiss = onDismiss
    }
}

/// Coordinates full-screen reader presentation above the root `TabView`.
@MainActor
@Observable
final class ReaderPresenter {
    var activeTarget: ReaderLaunchTarget?

    func present(_ target: ReaderLaunchTarget) {
        activeTarget = target
    }

    func dismiss() {
        activeTarget = nil
    }
}

@main
struct VeneraTVApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var appViewModel = AppViewModel()
    @State private var isSplashActive = true

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootTabView(appViewModel: appViewModel)

                // 启动页：光点沿图标 V 字母跑完 3 秒后淡出，进入推荐页
                if isSplashActive {
                    SplashView {
                        withAnimation(.easeOut(duration: 0.3)) {
                            isSplashActive = false
                        }
                    }
                    .transition(.opacity)
                    .zIndex(10)
                }
            }
            .preferredColorScheme(.dark)
            .task {
                await appViewModel.initialize()
            }
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .active else { return }
                Task {
                    await appViewModel.handleSceneDidBecomeActive()
                }
            }
        }
    }
}
