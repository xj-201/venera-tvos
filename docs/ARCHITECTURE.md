# Venera tvOS Architecture

## 1. Overview & Confirmed Product Boundaries

**Venera tvOS** is a native Swift 6 / SwiftUI application targeting **tvOS 18.0+** (Apple TV 4K) that runs existing Venera `.js` comic source plugins via Apple's built-in `JavaScriptCore` framework and the verbatim `Resources/init.js` contract.

### Enforced Architectural Constraints

1. **Pure Online Reader**: No offline comic downloads (`local.db`, `LocalManager`, `DownloadTask`, and `comic.archive` are intentionally omitted). Images are streamed over HTTPS and cached ephemerally in memory (`NSCache`) plus a bounded `Caches/VeneraImageCache` disk cache.
2. **Per-Source Account Bookshelf + Local Bookshelf**: The bookshelf displays each comic source's own account-bound remote favorites (supporting both single-folder and multi-folder sources). Enabled sources that declare no `favorites` each occupy one folder in a local bookshelf (`LocalBookshelfStore`) — snapshots live in `Caches/VeneraTV/local_bookshelf.json`, backed by an ID-only `UserDefaults` durable mirror (300 KB budget) that survives cache purges, hydrated progressively from the source and exportable/importable as JSON through the LAN companion page. See [ADR 0002](adr/0002-local-bookshelf.md).
3. **tvOS Authentication + LAN QR Companion**: Supports password login (with `retryZone` automatic `reLogin` on `"Login expired"`), cookie-field validation, and a native `NWListener` + `CIQRCodeGenerator` LAN HTTP companion webpage for importing Cookies/`localStorage` (for WebView-login sources) and uploading `.js` comic source files. No WebDAV sync.
4. **System Networking + App-Level Proxy**: `URLSession` uses the system network stack directly. There is **no in-app DNS override and no traffic interception**, but there **is** an app-level proxy (HTTP/HTTPS and SOCKS5) with a global default and a per-source `followGlobal` / `direct` / `proxied` policy — see §6.

---

## 2. Package & Module Structure

`Package.swift` (`swift-tools-version: 6.0`, platforms `.tvOS(.v18), .macOS(.v14)`) defines:

### 2.1 `VeneraCore` Library (`Sources/VeneraCore/`)

- **`Models/`** (17 `public Sendable` Swift 6 files):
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
  - `LocalBookshelfBackup.swift`: `LocalBookshelfBackup` (portable ID-only backup of the local bookshelf for LAN export/import), `LocalBookshelfImportSummary`
  - `ReaderModels.swift`: `PagedDirectionMode`, `ReaderModeCategory` (`singlePage` / `doublePageLeftToRight` / `doublePageRightToLeft` / `webtoon`), `ReadingMode` (5 persisted cases: `galleryLeftToRight`, `galleryRightToLeft`, `doublePageLeftToRight`, `doublePageRightToLeft`, `continuousTopToBottom`), `ImageLoadingConfig`, `ReaderPage`, `ReaderPageLoadState`, `ReaderChapterContext`
  - `ComicListDisplayModels.swift`: `ComicListDisplayField` (14 card metadata fields), `ComicListDisplayPreferences` (columns 4...7, max 3 fields, per-source field inference), `ComicCardDetailMetadata`
  - `ProxyModels.swift`: `ProxyType` (`http` / `socks5`), `GlobalProxyConfiguration`, `SourceProxyPolicy` (`followGlobal` / `direct` / `proxied`), `ProxyPreferences` (`UserDefaults` keys)
  - `VeneraStoragePaths.swift`: `VeneraStoragePaths.appStorageDirectory()` (tvOS → `Library/Caches`, macOS → `Application Support`), `ComicSourceIndexEntry`, `ComicSourceIndexParser`

- **`JSBridge/`** (9 files):
  - `JSBridgeProtocols.swift`: `SendableJSON`, `JSHTTPTransport` (`JSHTTPRequest`, `JSHTTPResponse`, `JSHTTPBody`), `JSCookieTransport`, `SourceDataPersistence`, `JSUIDelegate` (`JSDialogAction`), `JSLogDelegate` (`JSLogLevel`), `JSRuntimeEnvironment`, `JSBridgeDependencies`
  - `ArrayBufferBridge.swift`: `ArrayBufferBridge` (Data ↔ `ArrayBuffer`/`TypedArray`/`DataView`, insertion-ordered `orderedEntries(of:)` for JS Objects & ES6 `Map`, `SendableJSON`)
  - `CryptoBridge.swift`: `CryptoBridge` (UTF-8, GBK, Base64, Hex, MD5/SHA/HMAC, AES-ECB/CBC/CFB/OFB, RSA PKCS#1 decrypt)
  - `HTMLDocumentBridge.swift`: `HTMLDocumentStore`, `HTMLDocumentInstance`, `HTMLDOMNode`, `HTMLNodeKind`, `HTMLParserEngine`, `CSSSelectorEngine`
  - `ImageManipulationBridge.swift`: `PixelImageBuffer`, `ImageManipulationBridge` (CoreGraphics bitmap operations for `modifyImage`)
  - `SendMessageBridge.swift`: `SendMessageBridge` (sync return vs `JSValue(newPromiseIn:)` async dispatch for all `Resources/init.js` `sendMessage` methods)
  - `JSEngine.swift`: `JSEngine`, `RegisteredImageHooks`, `JSHookRegistrar` (serial dispatch queue isolating `JSContext`, loading `init.js` via explicit override/URL/`Bundle.main`/repo fallback)
  - `JSOperation.swift`: `JSOperation` + generation-guarded registry (one-shot settle, `cancelAll()` drains pending continuations so none outlives its context)
  - `JSNumericConversion.swift`: JS number ↔ Swift numeric conversion helpers (non-finite, ±2⁶³, string coercion)

- **`Sources/`** (3 files):
  - `FileSourceDataPersistence.swift`: `FileSourceDataPersistence` (`${key}.data` thread-safe JSON storage)
  - `ComicSourceParser.swift`: `ComicSourceParser` (parses `ComicSource.sources[key]`, wraps `account`, `favorites` + `retryZone`, `explore`, `category`, `categoryComics`, `search`, `comic`, comments, dynamic settings; omits `comic.archive`)
  - `ComicSourceManager.swift`: `actor ComicSourceManager` (loads/reloads/imports/deletes `.js` files, filters `favoriteSources` / `searchSources` / `exploreSources` / `categorySources`, manages auth/settings state)

- **`Services/`** (14 files):
  - `CookieStore.swift`: `CookieStore` (`JSCookieTransport`, `HTTPCookieStorage` + atomic `cookies.json` backing)
  - `NetworkClient.swift`: `NetworkClient` (`JSHTTPTransport`, `URLSession` async/await with redirect cookie sync)
  - `ImageCacheService.swift`: `actor ImageCacheService` (`NSCache` memory cache + size-bounded `Caches/VeneraImageCache` disk cache, `CGImageSource` downsampling, `onImageLoad`/`onThumbnailLoad`/`onResponse`/`modifyImage`/`onLoadFailed` execution)
  - `HistoryStore.swift`: `HistoryStorageBackend`, `JSONHistoryStorageBackend`, `actor HistoryStore` (atomic `history.json`, rejects `'local'`)
  - `AggregatedSearchService.swift`: `AggregatedSearchService` (concurrent `TaskGroup` first-page search across enabled sources)
  - `LANCompanionServer.swift`: `LANCompanionEvent`, `actor LANCompanionServer` (`NWListener` HTTP/1.1 + `CIQRCodeGenerator` PNG, one-time token auth, embedded mobile HTML for Cookie/JSON/`localStorage` session import and `.js` plugin upload)
  - `LANCompanionHTTPParser.swift`: incremental HTTP/1.1 parser (header 64 KiB, body 8 MiB, chunk-size line 256 B, trailer 8 KiB, +64 KiB chunked wire allowance; duplicate/conflicting `Content-Length` → 400, oversized → 413, non-`chunked` `Transfer-Encoding` → 501)
  - `LANCompanionPageRenderer.swift`: the mobile companion HTML page rendered by the LAN server
  - `LANConnectionRegistry.swift`: `LANLifecycleDefaults` (max 8 connections, 30 s idle timeout, 15 min session TTL) + per-connection lifecycle state
  - `LocalBookshelfStore.swift`: `actor LocalBookshelfStore` — per-source local favorites folders for sources without `favorites` (cache file + ID-only durable mirror, 300 KB budget, placeholder hydration, export/import backup)
  - `LocalBookshelfDurableStore.swift`: `LocalBookshelfDurableStore` protocol + `UserDefaultsDurableStore` adapter (keys `venera.localBookshelf.v1.<sourceKey>`)
  - `FavoriteStatusStore.swift`: `@MainActor @Observable` store for favorited `uniqueID`s (`favorite_status.json`)
  - `ComicMetadataEnricher.swift`: detail-derived card metadata cache for optional `ComicListDisplayField` rendering
  - `NetworkResourceLimit.swift`: `NetworkResponseBudget` presets (`javascript` 32 MiB, `image` 64 MiB, `lanSource` 16 MiB, `lanIndex` 16 MiB)

- **`ViewModels/`** (11 files):
  - `AppViewModel.swift`: `AppTab`, `AppDialogPrompt`, `AppViewModel` (root coordinator, services, child ViewModels, `AppJSUIDelegateBridge`, ViewModel factories)
  - `DiscoverViewModel.swift`
  - `SearchViewModel.swift`
  - `BookshelfViewModel.swift`
  - `ComicDetailViewModel.swift`
  - `CommentsViewModel.swift`
  - `ReaderViewModel.swift`
  - `HistoryViewModel.swift`
  - `SettingsViewModel.swift`: includes app-level proxy state (`proxyConfig`, `perSourceProxyPolicies`) and cache-limit preferences
  - `ReaderWindowPolicy.swift`: pure Foundation-only window math for the webtoon reader (`visibleIndex`, `imageRetentionRange`, `prefetchRange`, `materializationRange`, version gating). See the TL-07 limitation in [TESTING.md](TESTING.md)
  - `CategoryRandomSelection.swift`: pure helper for category "random re-roll" selection

### 2.2 `VeneraCoreTests` (`Tests/VeneraCoreTests/`, 31 files / 35 `XCTestCase` / 279 test functions)

Run with `swift test` on macOS. Grouped by area:

- **Models & parsing**: `ModelsTests`, `StorageAndIndexTests`, `ComicSourceParserAndManagerTests`, `CategorySearchAndTagSessionTests`
- **JSBridge contract & safety**: `JSBridgeContractTests`, `JSBridgeNumericAccessorTests`, `JSBoundarySafetyTests`, `HTMLAndCryptoBridgeTests`
- **Cancellation & promise lifecycle**: `JSEngineCancellationCoreTests`, `JSBridgePromiseLifecycleTests`, `JSLoadingLifecycleTests`, `AggregatedSearchCancellationTests`
- **Network limits**: `NetworkResponseLimitWP08ATests`
- **Image pipeline**: `ImageManipulationSafetyWP08BTests`, `ImageCacheLifecycleWP08CTests`
- **LAN companion**: `LANParserWP10ATests`, `LANRendererWP10ATests`, `LANLifecycleWP10BTests`, `LANDownloadSecurityWP10CTests`
- **Reader & storage**: `ReaderLifecycleWP04Tests`, `ReaderPreferencesAndMetricsTests`, `ReaderWindowPolicyWP09ATests`, `WebtoonWindowVirtualizationTests`, `StoragePerformanceWP06Tests`
- **Cookies & view models**: `CookieStoreScopeTests`, `ViewModelGenerationTests`, `CategoryRandomSelectionTests`
- **Wave regressions**: `Wave4CachePerSourceAndPreviewTests`, `Wave5DynamicSearchHistoryAndDisplayTests`, `Wave7ProxyCacheAndReaderModeTests`

### 2.2b `VeneraTVAppTests` (`Tests/VeneraTVAppTests/`, 1 file / 15 test functions)

XcodeGen **hosted** unit-test bundle (`TEST_HOST = VeneraTV.app`) declared in `project.yml`, **not** in `Package.swift` — `Sources/VeneraTVApp` is outside the SwiftPM package, so a `.testTarget` there would break `swift test`.

- `TVLayoutTests.swift`: `TVLayout` grid math (usable width 1644 pt, spacing monotonicity, per-column card width, row chunking, duplicate-`uniqueID` de-duplication)

Status: **NOT_RUN** — never compiled or executed. See [TESTING.md](TESTING.md).

### 2.3 `VeneraTVApp` (`Sources/VeneraTVApp/`, 24 Swift files — Xcode tvOS App Target)

- `Info.plist`: Includes `NSLocalNetworkUsageDescription` and `NSAppTransportSecurity` (`NSAllowsLocalNetworking`, `NSAllowsArbitraryLoads`).
- `App/`: `VeneraTVApp.swift` (`@main`, `ComicRoute`, `ReaderLaunchTarget`, `ReaderPresenter`), `RootTabView.swift`, `SplashView.swift` (启动页：放大 App 图标，光点沿 V 笔画跑动 3 秒后淡出)
- `Components/`: `TVFocusStyles.swift` (`TVLayout`, `TVComicGrid`, `TVIndexedComic`, `TVGridRowChunk`, `TVPosterCardButtonStyle`, `TVPillButtonStyle`, `TVSurfaceCardButtonStyle`, `TVEmptyStateView`, `TVErrorRetryView`, `TVNoSourcesOnboardingView`), `AsyncCachedImage.swift`, `ComicCardView.swift`, `JSDialogOverlayView.swift` (`JSDialogPromptView`), `TVPillSearchField.swift`, `TVWheelAdjustControl.swift` (`TVWheelSoundPlayer`)
- `Views/Discover/`: `DiscoverView.swift`, `CategoryBrowseView.swift`, `CategoryComicsView.swift` (`CategoryComicsView`, `RankingComicsView`)
- `Views/Search/`: `AggregatedSearchView.swift`, `SourceSearchResultView.swift`
- `Views/Bookshelf/`: `SourceBookshelfView.swift`
- `Views/History/`: `HistoryView.swift`
- `Views/Settings/`: `SettingsView.swift`, `SourceManagementView.swift` (`SourceManagementView`, `SourceDetailSettingsView`), `LANCompanionView.swift`
- `Views/Detail/`: `ComicDetailView.swift`, `CommentsView.swift`
- `Views/Reader/`: `OnlineReaderView.swift`, `ReaderTimelinePreviewOverlay.swift`, `TVReaderHardwareViews.swift` (webtoon container: reuse pool, numeric slot heights, manual `contentSize`, reading-position compensation)

---

## 3. High-Level Architecture Diagram

```mermaid
flowchart TD
    subgraph TVApp["VeneraTVApp (tvOS 18+ SwiftUI)"]
        Views["RootTabView & Feature Views<br/>Focus Engine + Siri Remote"]
        InfoPlist["Info.plist<br/>NSLocalNetworkUsageDescription"]
    end

    subgraph Core["VeneraCore (Swift 6 Package Library)"]
        VM["ViewModels (@MainActor @Observable)<br/>App / Discover / Search / Bookshelf<br/>Detail / Comments / Reader / History / Settings"]
        Models["Models (16 Sendable Types)"]
        Services["Services<br/>NetworkClient (+proxy) / CookieStore / ImageCacheService<br/>HistoryStore / AggregatedSearchService<br/>LANCompanionServer / LANCompanionHTTPParser"]
        Sources["Sources<br/>ComicSourceManager & ComicSourceParser"]
        JSBridge["JSBridge<br/>JSEngine + SendMessageBridge"]
    end

    subgraph Assets["Reused Venera Runtime Assets"]
        InitJS["Resources/init.js<br/>(Verbatim 1525 lines)"]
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
| **推荐 (`discover`)** | `DiscoverView` | Source switcher; explore feeds (`singlePageWithMultiPart`, `multiPageComicList`, `mixed`), `CategoryBrowseView`, `CategoryComicsView`, `RankingComicsView` |
| **搜索 (`search`)** | `AggregatedSearchView` | Siri dictation / Continuity Keyboard search bar, source filter chips, search history, concurrent per-source shelves, `SourceSearchResultView` drilldown |
| **书架 (`bookshelf`)** | `SourceBookshelfView` | `NavigationSplitView`: sources with `favorites != nil` & login badge on left; account login (password / cookies / LAN QR) or single/multi-folder remote favorites on right |
| **历史 (`history`)** | `HistoryView` | Recently read online comics via `HistoryStore` with resume reading (`ReaderLaunchTarget`) |
| **设置 (`settings`)** | `SettingsView` | `SourceManagementView` (import/enable/delete `.js` + `SourceDetailSettingsView`), `LANCompanionView` (QR + URL), default `ReadingMode`, `ImageCacheService` usage/clear |

- **Navigation Shell**: `RootTabView` uses the native tvOS 18 `TabView` with `.tabViewStyle(.sidebarAdaptable)` — five tabs: 推荐 / 搜索 / 书架 / 历史 / 设置. There is no custom drawer or top tab bar. Shared UI primitives live in `Components/TVFocusStyles.swift`: `TVPillButtonStyle` (62pt pill buttons), `TVKnobSwitch` (84×48 horizontal knob switch with accessibility label/value), `TVAlignedTextField` (`UITextField` bridge with centered vertical/horizontal text alignment), and `.tvModalBackdrop()` (ultraThinMaterial + dark tint for full-screen modal covers). LAN companion, comments, rating, description, and favorite-folder pickers are presented with `.fullScreenCover` instead of `.sheet`, because tvOS sheets have a fixed system size.

- **Siri Remote Mapping**:
  - **Directional Swipe/Click**: Focus Engine navigation across cards, shelves, folders, and chapters.
  - **Select (Center Click)**: Open `ComicDetailView`, enter folder, start/resume reading, or advance page in `OnlineReaderView` (single click turns the page immediately when not zoomed; when the current page is in a failed state it retries that page instead; while zoomed, single click is a no-op and Menu/Back resets zoom).
  - **Select Long Press (0.5s, reader)**: Toggle zoom in `OnlineReaderView` (paged and webtoon); zoomed directional input pans, and Menu/Back resets zoom. The previous delayed double-select zoom window was removed.
  - **Menu (`.onExitCommand`)**: Dismiss reader HUD or close `OnlineReaderView` / modals; inside comments it closes the comments view directly.
  - **Play/Pause (`.onPlayPauseCommand`)**: Toggle reader HUD overlay (chapter picker, LTR/RTL/Webtoon mode switch, chapter comments). Inside comments (detail or chapter), a single press focuses the comment composer when the source supports sending comments.
  - **Long Press (`.contextMenu`)**: Quick actions on `ComicCardView` (e.g., favorite/remove/open detail).

---

## 6. App-Level Proxy (`NetworkClient`)

`Sources/VeneraCore/Models/ProxyModels.swift` + `Services/NetworkClient.swift`.

```mermaid
flowchart LR
    VM["SettingsViewModel<br/>(UserDefaults persistence)"]
    NC["NetworkClient"]
    Store["LockedProxySessionStore"]
    Direct["URLSession (direct)"]
    Proxied["URLSession (+ connectionProxyDictionary)"]

    VM -->|configureProxy(globalConfig:perSourcePolicies:)| NC
    NC --> Store
    Store --> Direct
    Store --> Proxied
```

| Type | Values | Semantics |
|---|---|---|
| `ProxyType` | `.http`, `.socks5` | Protocol written into `connectionProxyDictionary` (`HTTPProxy`/`HTTPSProxy` vs `SOCKSProxy`) |
| `GlobalProxyConfiguration` | `isEnabled`, `type`, `host`, `port` (default 7890), optional credentials | `isEffectivelyActive` = enabled **and** non-empty host **and** port in `1...65535` |
| `SourceProxyPolicy` | `.followGlobal` (default), `.direct`, `.proxied` | Per-source override consulted on every request via `shouldUseProxy(for:)` |

Behavioural notes:

- Two `URLSession`s are kept (direct + proxied); the active one is chosen per request from the source policy, so a `direct` source is not silently routed through the proxy.
- Credentials are persisted in `UserDefaults` (`venera.tvos.proxy.globalConfig`), **not** the Keychain. This is a known weakness on a shared device.
- The proxy affects source HTTP traffic only. `LANCompanionServer` is an inbound `NWListener` and is unaffected.
- **No DNS override and no traffic interception** exists; the proxy is the only network indirection.

---

## 7. Cancellation Model

Cancellation is layered, and the layers are deliberately independent:

| Layer | Mechanism | Scope | Known limit |
|---|---|---|---|
| SwiftUI / ViewModel | `Task` cancellation, `TaskGroup` | Per user action (leave search, change source, exit reader) | — |
| `AggregatedSearchService` | `withTaskCancellationHandler` + `Task.isCancelled` checks | One aggregated search across all enabled sources | Cancels **transport-scoped**, not per-evaluate (WP-07B) |
| `SendMessageBridge` | `JSHTTPTaskRegistry.cancelAll(transportID:)` | **Every** in-flight JS HTTP Task on that transport | Can affect concurrent requests from other callers (WP-07B) |
| `JSOperation` | `cancelAll()` on `reset()` + generation guard | All pending continuations in the current JS context | — |
| `ReaderViewModel` | `cancelAllPageTasks()` | Page image tasks on reader teardown | — |

Two invariants keep this safe:

1. **One-shot settle.** A callback may only settle while its own operation is still registered under the same generation (`JSOperation.isCurrent(id:generation:)`). Stale, reset, and cancelled operations fail that check, so a late transport response cannot write to a Promise that was already rejected.
2. **Generation bump after rejection.** `reset()` rejects pending Promises first, *then* increments the generation, so `cancelAll()` cannot double-settle.

> The transport-scoped granularity is a **registered limitation**, not an oversight: precise per-`evaluate` scoping would require `JSEngine` changes outside the WP-07B write scope. See [TESTING.md §4.2](TESTING.md).

---

## 8. LAN Companion Security Limits

`LANCompanionServer` is an inbound HTTP/1.1 server on the local network. Its limits are deliberate and centralised:

| Limit | Value | Source |
|---|---|---|
| Max concurrent connections | 8 | `LANLifecycleDefaults.maximumConnections` |
| Per-connection idle timeout | 30 s | `LANLifecycleDefaults.idleTimeout` |
| Session (QR token) TTL | 15 min | `LANLifecycleDefaults.sessionTTL` |
| Max request header | 64 KiB | `LANCompanionHTTPParser.Limits` |
| Max request body | 8 MiB | same |
| Max chunk-size line | 256 B | same |
| Max trailer | 8 KiB | same |
| Chunked wire allowance | +64 KiB | `chunkOverheadAllowance` |

Authorization: a **one-time token** delivered via the QR URL, accepted from the query string, the `x-companion-token` header, or a token-only JSON body. Expired sessions return 403 with a distinct "expired" message so a stale QR code fails immediately after a restart.

Hardening decisions:

- `Content-Length` duplicates (even with identical values) → 400; `Content-Length` + `Transfer-Encoding` → 400; non-ASCII/empty/negative/`+5`/`5, 5`/`0x10`/`1e3` → 400.
- `Transfer-Encoding` accepts **exactly** `chunked`; `gzip`, `gzip, chunked`, `chunked, chunked`, `identity` → 501.
- ``.handling` connections are exempt from idle eviction, so a slow source import is never killed by the read-idle timer.

Registered limitations:

- **Private / loopback addresses remain allowed** as source install targets (`192.168.x.x`, `10.x.x.x`, `172.16-31.x.x`, `127.0.0.1`, `169.254.x.x`). Only the `http`/`https` scheme is whitelisted; there is no host/IP classification (WP-10C). This is an intentional product choice — LAN-hosted sources (`lanraragi` / `komga` / `kavita`) need it — but it leaves a private-network SSRF surface.
- **chunked 413 uses the encoded wire length**, so chunk metadata counts toward the cap and can trip it slightly before the pure body limit (WP-10A P2).

---

## 9. Storage Paths

tvOS sandbox facts drive this design: `Library/Documents` and `Library/Application Support` are **not writable** by sandboxed tvOS apps (`NSFileWriteNoPermissionError`, code 513). Only `Library/Caches` and `tmp` are writable.

`VeneraStoragePaths.appStorageDirectory()` (`Sources/VeneraCore/Models/VeneraStoragePaths.swift`):

| Platform | Root |
|---|---|
| tvOS / iOS | `Library/Caches/VeneraTV/` (falls back to `tmp`) |
| macOS | `Library/Application Support/VeneraTV/` (falls back to `tmp`) |

Files written under that directory:

| Path | Owner | Contents |
|---|---|---|
| `comic_source/` | `ComicSourceManager` | Installed `.js` source plugins |
| `comic_source/<key>.data` | `FileSourceDataPersistence` | Per-source JSON: `account`, `settings`, custom `loadData` blobs (`/` and `..` are sanitised out of the key) |
| `cookies.json` | `CookieStore` | `HTTPCookieStorage` mirror, written atomically |
| `history.json` | `JSONHistoryStorageBackend` | Online reading history; rejects `'local'` |
| `favorite_status.json` | `FavoriteStatusStore` | Favorited `uniqueID`s |
| `Library/Caches/VeneraImageCache/` | `ImageCacheService` | Size-bounded disk image cache (default 512 MB, 7-day age cap) |

Because everything sits under `Caches`, **tvOS may purge it under storage pressure**. Installed sources and login state can disappear; this is an accepted trade-off of the sandbox, not a bug. `UserDefaults` (proxy config, display preferences, cache limits) is not affected.

---

## 10. Verification Status

This document describes the code as of `72c1dfb`. **No claim here has been validated by a compile, a test run, or a device** — see [TESTING.md](TESTING.md) for the authoritative NOT_RUN list. In particular, reader webtoon windowing, focus-engine behaviour, and gesture/memory characteristics have zero automated coverage.
