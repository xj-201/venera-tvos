# Venera tvOS Architecture

## 1. Overview & Confirmed Product Boundaries

**Venera tvOS** is a native Swift 6 / SwiftUI application targeting **tvOS 17.0+** (Apple TV 4K) that runs existing Venera `.js` comic source plugins via Apple's built-in `JavaScriptCore` framework and the verbatim `Resources/init.js` contract.

### Enforced Architectural Constraints

1. **Pure Online Reader**: No offline comic downloads (`local.db`, `LocalManager`, `DownloadTask`, and `comic.archive` are intentionally omitted). Images are streamed over HTTPS and cached ephemerally in memory (`NSCache`) plus a bounded `Caches/VeneraImageCache` disk cache.
2. **Per-Source Account Bookshelf Only**: The bookshelf displays each comic source's own account-bound remote favorites (supporting both single-folder and multi-folder sources). There is no cross-source local bookshelf (`local_favorite.db`, `folder_sync` are omitted).
3. **tvOS Authentication + LAN QR Companion**: Supports password login (with `retryZone` automatic `reLogin` on `"Login expired"`), cookie-field validation, and a native `NWListener` + `CIQRCodeGenerator` LAN HTTP companion webpage for importing Cookies/`localStorage` (for WebView-login sources) and uploading `.js` comic source files. No WebDAV sync.
4. **System / Router Networking Only**: `URLSession` uses the system and router network stack directly; no in-app proxy or DNS override settings UI exists.

---

## 2. Package & Module Structure

`Package.swift` (`swift-tools-version: 6.0`, platforms `.tvOS(.v17), .macOS(.v14)`) defines:

### 2.1 `VeneraCore` Library (`Sources/VeneraCore/`)

- **`Models/`** (13 `public Sendable` Swift 6 files):
  - `AppError.swift`: `AppError` (incl. `isLoginExpired`, `fromJSError(_:sourceKey:)`)
  - `Comic.swift`: `Comic`, `ComicID`, `ComicPageResult`
  - `ComicChapters.swift`: `ComicChapter`, `ComicChapterGroup`, `ComicChapters` (order-preserving flat/grouped chapters)
  - `ComicDetails.swift`: `ComicTagGroup`, `ComicDetails` (`findAuthor()`, `findUpdateTime()`, `toComic()`)
  - `Comment.swift`: `CommentVoteStatus`, `Comment`, `CommentPageResult`
  - `ExploreModels.swift`: `PageJumpAction`, `PageJumpTarget`, `ExplorePageType`, `ExplorePageDescriptor`, `ExplorePart`, `ExploreMixedItem`, `ExplorePageContent`
  - `CategoryModels.swift`: `CategoryItem`, `CategoryPartType`, `CategoryPart`, `CategoryPageData`, `FilterOptionItem`, `CategoryOptionGroup`, `RankingDescriptor`
  - `FavoriteModels.swift`: `FavoriteConfig`, `FavoriteFolder`, `FavoriteFoldersResult`
  - `AccountModels.swift`: `AccountLoginMethod`, `AccountConfigDescriptor`, `AccountAuthState`, `StoredCookie`, `LANCompanionSessionInfo`, `WebviewSessionImportPayload`
  - `SearchModels.swift`: `SearchOptionType`, `SearchOptionGroup`, `SearchSourceDescriptor`, `AggregatedSearchStatus`, `AggregatedSearchGroup`
  - `ComicSourceDescriptor.swift`: `SourceSettingSelectOption`, `SourceSettingType`, `SourceSettingValue`, `SourceSettingItem`, `SourceLinkHandlerDescriptor`, `ComicSourceDescriptor`
  - `HistoryItem.swift`: `HistoryItem` (1-based chapter/page progress, `readEpisodes`, `readEpisodeKey(chapterNumber:groupNumber:)`)
  - `ReaderModels.swift`: `ReadingMode` (`leftToRight`, `rightToLeft`, `webtoon`), `ImageLoadingConfig`, `ReaderPage`, `ReaderPageLoadState`, `ReaderChapterContext`

- **`JSBridge/`** (7 files):
  - `JSBridgeProtocols.swift`: `SendableJSON`, `JSHTTPTransport` (`JSHTTPRequest`, `JSHTTPResponse`, `JSHTTPBody`), `JSCookieTransport`, `SourceDataPersistence`, `JSUIDelegate` (`JSDialogAction`), `JSLogDelegate` (`JSLogLevel`), `JSRuntimeEnvironment`, `JSBridgeDependencies`
  - `ArrayBufferBridge.swift`: `ArrayBufferBridge` (Data ↔ `ArrayBuffer`/`TypedArray`/`DataView`, insertion-ordered `orderedEntries(of:)` for JS Objects & ES6 `Map`, `SendableJSON`)
  - `CryptoBridge.swift`: `CryptoBridge` (UTF-8, GBK, Base64, Hex, MD5/SHA/HMAC, AES-ECB/CBC/CFB/OFB, RSA PKCS#1 decrypt)
  - `HTMLDocumentBridge.swift`: `HTMLDocumentStore`, `HTMLDocumentInstance`, `HTMLDOMNode`, `HTMLNodeKind`, `HTMLParserEngine`, `CSSSelectorEngine`
  - `ImageManipulationBridge.swift`: `PixelImageBuffer`, `ImageManipulationBridge` (CoreGraphics bitmap operations for `modifyImage`)
  - `SendMessageBridge.swift`: `SendMessageBridge` (sync return vs `JSValue(newPromiseIn:)` async dispatch for all `Resources/init.js` `sendMessage` methods)
  - `JSEngine.swift`: `JSEngine`, `RegisteredImageHooks`, `JSHookRegistrar` (serial dispatch queue isolating `JSContext`, loading `init.js` via explicit override/URL/`Bundle.main`/repo fallback)

- **`Sources/`** (3 files):
  - `FileSourceDataPersistence.swift`: `FileSourceDataPersistence` (`${key}.data` thread-safe JSON storage)
  - `ComicSourceParser.swift`: `ComicSourceParser` (parses `ComicSource.sources[key]`, wraps `account`, `favorites` + `retryZone`, `explore`, `category`, `categoryComics`, `search`, `comic`, comments, dynamic settings; omits `comic.archive`)
  - `ComicSourceManager.swift`: `actor ComicSourceManager` (loads/reloads/imports/deletes `.js` files, filters `favoriteSources` / `searchSources` / `exploreSources` / `categorySources`, manages auth/settings state)

- **`Services/`** (6 files):
  - `CookieStore.swift`: `CookieStore` (`JSCookieTransport`, `HTTPCookieStorage` + atomic `cookies.json` backing)
  - `NetworkClient.swift`: `NetworkClient` (`JSHTTPTransport`, `URLSession` async/await with redirect cookie sync)
  - `ImageCacheService.swift`: `actor ImageCacheService` (`NSCache` memory cache + size-bounded `Caches/VeneraImageCache` disk cache, `CGImageSource` downsampling, `onImageLoad`/`onThumbnailLoad`/`onResponse`/`modifyImage`/`onLoadFailed` execution)
  - `HistoryStore.swift`: `HistoryStorageBackend`, `JSONHistoryStorageBackend`, `actor HistoryStore` (atomic `history.json`, rejects `'local'`)
  - `AggregatedSearchService.swift`: `AggregatedSearchService` (concurrent `TaskGroup` first-page search across enabled sources)
  - `LANCompanionServer.swift`: `LANCompanionEvent`, `actor LANCompanionServer` (`NWListener` HTTP/1.1 + `CIQRCodeGenerator` PNG, one-time token auth, embedded mobile HTML for Cookie/JSON/`localStorage` session import and `.js` plugin upload)

- **`ViewModels/`** (9 `@MainActor @Observable public final class` ViewModels):
  - `AppViewModel.swift`: `AppTab`, `AppDialogPrompt`, `AppViewModel` (root coordinator, services, child ViewModels, `AppJSUIDelegateBridge`, ViewModel factories)
  - `DiscoverViewModel.swift`
  - `SearchViewModel.swift`
  - `BookshelfViewModel.swift`
  - `ComicDetailViewModel.swift`
  - `CommentsViewModel.swift`
  - `ReaderViewModel.swift`
  - `HistoryViewModel.swift`
  - `SettingsViewModel.swift`

### 2.2 `VeneraCoreTests` (`Tests/VeneraCoreTests/`, 4 files)

- `ModelsTests.swift`
- `HTMLAndCryptoBridgeTests.swift`
- `JSBridgeContractTests.swift`
- `ComicSourceParserAndManagerTests.swift`

### 2.3 `VeneraTVApp` (`Sources/VeneraTVApp/`, 20 files — Xcode tvOS App Target)

- `Info.plist`: Includes `NSLocalNetworkUsageDescription` and `NSAppTransportSecurity` (`NSAllowsLocalNetworking`, `NSAllowsArbitraryLoads`).
- `App/`: `VeneraTVApp.swift` (`@main`, `ComicRoute`, `ReaderLaunchTarget`, `ReaderPresenter`), `RootTabView.swift`
- `Components/`: `TVFocusStyles.swift` (`TVLayout`, `TVPosterCardButtonStyle`, `TVPillButtonStyle`, `TVSurfaceCardButtonStyle`, `TVEmptyStateView`, `TVErrorRetryView`, `TVNoSourcesOnboardingView`), `AsyncCachedImage.swift`, `ComicCardView.swift`, `JSDialogOverlayView.swift` (`JSDialogPromptView`)
- `Views/Discover/`: `DiscoverView.swift`, `CategoryBrowseView.swift`, `CategoryComicsView.swift` (`CategoryComicsView`, `RankingComicsView`)
- `Views/Search/`: `AggregatedSearchView.swift`, `SourceSearchResultView.swift`
- `Views/Bookshelf/`: `SourceBookshelfView.swift`
- `Views/History/`: `HistoryView.swift`
- `Views/Settings/`: `SettingsView.swift`, `SourceManagementView.swift` (`SourceManagementView`, `SourceDetailSettingsView`), `LANCompanionView.swift`
- `Views/Detail/`: `ComicDetailView.swift`, `CommentsView.swift`
- `Views/Reader/`: `OnlineReaderView.swift`

---

## 3. High-Level Architecture Diagram

```mermaid
flowchart TD
    subgraph TVApp["VeneraTVApp (tvOS 17+ SwiftUI)"]
        Views["RootTabView & Feature Views<br/>Focus Engine + Siri Remote"]
        InfoPlist["Info.plist<br/>NSLocalNetworkUsageDescription"]
    end

    subgraph Core["VeneraCore (Swift 6 Package Library)"]
        VM["ViewModels (@MainActor @Observable)<br/>App / Discover / Search / Bookshelf<br/>Detail / Comments / Reader / History / Settings"]
        Models["Models (13 Sendable Types)"]
        Services["Services<br/>NetworkClient / CookieStore / ImageCacheService<br/>HistoryStore / AggregatedSearchService / LANCompanionServer"]
        Sources["Sources<br/>ComicSourceManager & ComicSourceParser"]
        JSBridge["JSBridge<br/>JSEngine + SendMessageBridge"]
    end

    subgraph Assets["Reused Venera Runtime Assets"]
        InitJS["Resources/init.js<br/>(Verbatim 1519 lines)"]
        Plugins[".js Comic Source Plugins"]
    end

    Views --> VM
    VM --> Models
    VM --> Services
    VM --> Sources
    Services --> Models
    Sources --> JSBridge
    Sources --> Models
    JSBridge --> Services
    JSBridge --> InitJS
    JSBridge --> Plugins
```

---

## 4. Core Runtime Flows

### 4.1 JS ↔ Swift `sendMessage` Bridge & Concurrency

```mermaid
sequenceDiagram
    participant VM as DiscoverViewModel / SearchViewModel (@MainActor)
    participant Parser as ComicSourceParser
    participant Engine as JSEngine (Serial Queue)
    participant Bridge as SendMessageBridge
    participant Net as NetworkClient (URLSession)

    VM->>Parser: search(sourceKey:keyword:options:page:)
    Parser->>Engine: evaluate(...) async
    Engine->>Bridge: sendMessage({ method: "http", ... })
    Bridge-->>Engine: JSValue(newPromiseIn: context)
    Engine->>Net: sendRequest(_:) (async)
    Net-->>Engine: JSHTTPResponse
    Engine->>Engine: settle JS Promise on JS queue
    Engine-->>Parser: transformed Sendable result
    Parser-->>VM: ComicPageResult
```

- All `JSContext` evaluations execute on `JSEngine`'s dedicated serial dispatch queue (`com.venera.jsruntime.serial`) so SwiftUI Focus Engine animations on `@MainActor` remain uninterrupted.
- Synchronous `sendMessage` calls (`convert`, `html`, `cookie`, `load_data`, `save_data`, `delete_data`, `load_setting`, `isLogged`, `random`, `uuid`, `log`, `getLocale`, `getPlatform`, `image`, sync `UI`) return `JSValue` immediately.
- Asynchronous `sendMessage` calls (`http`, `delay`, `UI.showDialog`, `UI.showInputDialog`, `UI.showSelectDialog`, `setClipboard`, `getClipboard`, `compute`) return JS `Promise` objects created via `JSValue(newPromiseIn:)` and settle back onto the JS queue.

### 4.2 Per-Source Account Bookshelf & `retryZone` Auto Re-Login

```mermaid
sequenceDiagram
    participant UI as SourceBookshelfView
    participant VM as BookshelfViewModel
    participant Parser as ComicSourceParser
    participant JS as ComicSource.favorites

    UI->>VM: selectSource(sourceKey)
    alt Not logged in
        VM-->>UI: Show Login (Password / Cookies / LAN QR Companion)
    else Logged in
        VM->>Parser: loadFavoriteFolders / loadFavoriteComics
        Parser->>JS: favorites.loadFolders() or loadComics(...)
        alt Error matches AppError.isLoginExpired & password saved
            JS-->>Parser: throw "Login expired"
            Parser->>JS: account.login(savedUser, savedPwd)
            JS-->>Parser: success
            Parser->>JS: retry original favorites call
        end
        JS-->>Parser: FavoriteFoldersResult / ComicPageResult
        Parser-->>VM: Updated bookshelf state
    end
```

### 4.3 LAN QR Companion Flow (`LANCompanionServer`)

Because tvOS lacks `WKWebView` and a general file picker:
1. User opens **LAN Companion** from `SettingsView` / `SourceManagementView` or from a WebView-login prompt in `SourceBookshelfView`.
2. `LANCompanionServer.start(targetSourceKey:)` binds an ephemeral local TCP port via `NWListener`, generates a random one-time token, detects the Apple TV LAN IPv4 address, and creates `http://<lan-ip>:<port>/?token=<token>`.
3. `CIQRCodeGenerator` renders the QR code PNG displayed in `LANCompanionView`.
4. From a phone/Mac browser on the same Wi-Fi network, the user either:
   - Submits Cookies / Cookie header / `localStorage` JSON for a chosen source -> `AppViewModel` routes it to `ComicSourceParser.importWebviewSession`, updating `CookieStore` + `_localStorage` and invoking `onLoginSuccess()`, or
   - Uploads a `.js` comic source file -> `AppViewModel` calls `ComicSourceManager.importSource(script:fileName:)` and reloads source lists.

### 4.4 Pure Online Reader & 4K Memory Management

- `OnlineReaderView` + `ReaderViewModel` support **Left-to-Right** (`leftToRight`), **Right-to-Left** (`rightToLeft`), and **Vertical Webtoon** (`webtoon`) modes.
- `ReaderViewModel.preloadWindow(around:)` preloads pages `index + 1 ... index + 3` via `ImageCacheService`, executing `comic.onImageLoad` (headers, method/body, `onResponse`, `modifyImage` tile descrambling, `onLoadFailed`).
- `ImageCacheService` pairs an in-memory `NSCache` with a size-capped `Caches/VeneraImageCache` disk cache and `CGImageSource` (`ImageIO`) downsampling to stay within Apple TV 4K memory budgets without storing permanent offline comic downloads.

---

## 5. tvOS UI & Siri Remote Navigation

| Tab (`AppTab`) | Root View | Primary Subviews & Responsibilities |
|---|---|---|
| **发现 (`discover`)** | `DiscoverView` | Source switcher; explore feeds (`singlePageWithMultiPart`, `multiPageComicList`, `mixed`), `CategoryBrowseView`, `CategoryComicsView`, `RankingComicsView` |
| **搜索 (`search`)** | `AggregatedSearchView` | Siri dictation / Continuity Keyboard search bar, source filter chips, search history, concurrent per-source shelves, `SourceSearchResultView` drilldown |
| **书架 (`bookshelf`)** | `SourceBookshelfView` | `NavigationSplitView`: sources with `favorites != nil` & login badge on left; account login (password / cookies / LAN QR) or single/multi-folder remote favorites on right |
| **历史 (`history`)** | `HistoryView` | Recently read online comics via `HistoryStore` with resume reading (`ReaderLaunchTarget`) |
| **设置 (`settings`)** | `SettingsView` | `SourceManagementView` (import/enable/delete `.js` + `SourceDetailSettingsView`), `LANCompanionView` (QR + URL), default `ReadingMode`, `ImageCacheService` usage/clear |

- **Siri Remote Mapping**:
  - **Directional Swipe/Click**: Focus Engine navigation across cards, shelves, folders, and chapters.
  - **Select (Center Click)**: Open `ComicDetailView`, enter folder, start/resume reading, or advance page in `OnlineReaderView`.
  - **Menu (`.onExitCommand`)**: Dismiss reader HUD or close `OnlineReaderView` / modals.
  - **Play/Pause (`.onPlayPauseCommand`)**: Toggle reader HUD overlay (chapter picker, LTR/RTL/Webtoon mode switch, chapter comments).
  - **Long Press (`.contextMenu`)**: Quick actions on `ComicCardView` (e.g., favorite/remove/open detail).
