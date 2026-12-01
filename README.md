# Venera tvOS

Native **Swift 6 / SwiftUI** comic reader for **Apple TV (tvOS 17.0+)** that directly reuses existing Venera `.js` comic source plugins via `JavaScriptCore` and Venera's `assets/init.js` contract.

> **Pure Online Edition**: Designed specifically for Apple TV living-room reading — no offline comic downloads, no cross-source local bookshelf, no WebDAV sync, and no in-app proxy/DNS settings.

---

## Key Features

- **Venera `.js` Plugin Compatibility**: Executes community Venera comic source plugins using native `JavaScriptCore` (`JSEngine`) + `Resources/init.js` + Swift `SendMessageBridge` (`http`, `html` CSS selectors, `convert` crypto/encoding, `cookie`, `image` tile descrambling, `load_data`/`save_data`).
- **Discover, Categories & Rankings**: Browse each comic source's explore shelves, category tags (`fixed` / `random` / `dynamic`), dynamic option filters, and rankings (`DiscoverView`, `CategoryBrowseView`, `CategoryComicsView`).
- **Concurrent Aggregated Search**: Search across multiple enabled comic sources in parallel (`AggregatedSearchService` with `TaskGroup`) with per-source horizontal result shelves and single-source drilldown (`AggregatedSearchView`, `SourceSearchResultView`).
- **Per-Source Account Bookshelf**: Displays each comic source's own account-bound remote favorites (`SourceBookshelfView` + `BookshelfViewModel`), supporting password login (+ `retryZone` auto `reLogin` on `"Login expired"`), cookie validation, and single/multi-folder remote management.
- **Comic Details & Source Comments**: Full metadata, tag jumps, ordered flat/grouped chapters, account favorite picker, like/star rating, and paginated comments with replies/likes/votes (`ComicDetailView`, `CommentsView`).
- **Online Reader (tvOS 4K)**: Left-to-Right, Right-to-Left, and Vertical Webtoon modes (`OnlineReaderView` + `ReaderViewModel`) with Siri Remote navigation, Play/Pause HUD, sliding-window preloading (`index + 1 ... index + 3`), and `CGImageSource` downsampling (`ImageCacheService`).
- **LAN QR Code Companion (`LANCompanionServer`)**: Built-in `NWListener` HTTP server + `CIQRCodeGenerator` QR code (`LANCompanionView`) so you can upload `.js` source files or import Cookies/`localStorage` for WebView-login sources straight from your phone.

---

## Project Layout

```text
venera-tvos/
├── Package.swift                                  # Swift 6 SPM manifest (VeneraCore + VeneraCoreTests)
├── README.md
├── Resources/
│   └── init.js                                    # Verbatim copy of Venera assets/init.js
├── docs/
│   ├── ARCHITECTURE.md                            # Layered Swift 6 architecture & runtime flows
│   └── SOURCE_COMPATIBILITY.md                    # JSBridge & ComicSource API compatibility matrix
├── Sources/
│   ├── VeneraCore/
│   │   ├── Models/                                # 13 public Sendable data & error models
│   │   │   ├── AccountModels.swift
│   │   │   ├── AppError.swift
│   │   │   ├── CategoryModels.swift
│   │   │   ├── Comic.swift
│   │   │   ├── ComicChapters.swift
│   │   │   ├── ComicDetails.swift
│   │   │   ├── ComicSourceDescriptor.swift
│   │   │   ├── Comment.swift
│   │   │   ├── ExploreModels.swift
│   │   │   ├── FavoriteModels.swift
│   │   │   ├── HistoryItem.swift
│   │   │   ├── ReaderModels.swift
│   │   │   └── SearchModels.swift
│   │   ├── JSBridge/                              # JavaScriptCore runtime & sendMessage handlers
│   │   │   ├── ArrayBufferBridge.swift
│   │   │   ├── CryptoBridge.swift
│   │   │   ├── HTMLDocumentBridge.swift
│   │   │   ├── ImageManipulationBridge.swift
│   │   │   ├── JSBridgeProtocols.swift
│   │   │   ├── JSEngine.swift
│   │   │   └── SendMessageBridge.swift
│   │   ├── Sources/                               # Plugin parsing & lifecycle
│   │   │   ├── ComicSourceManager.swift
│   │   │   ├── ComicSourceParser.swift
│   │   │   └── FileSourceDataPersistence.swift
│   │   ├── Services/                              # System network, cookies, cache, history, search, LAN HTTP
│   │   │   ├── AggregatedSearchService.swift
│   │   │   ├── CookieStore.swift
│   │   │   ├── HistoryStore.swift
│   │   │   ├── ImageCacheService.swift
│   │   │   ├── LANCompanionServer.swift
│   │   │   └── NetworkClient.swift
│   │   └── ViewModels/                            # @MainActor @Observable ViewModels
│   │       ├── AppViewModel.swift
│   │       ├── BookshelfViewModel.swift
│   │       ├── ComicDetailViewModel.swift
│   │       ├── CommentsViewModel.swift
│   │       ├── DiscoverViewModel.swift
│   │       ├── HistoryViewModel.swift
│   │       ├── ReaderViewModel.swift
│   │       ├── SearchViewModel.swift
│   │       └── SettingsViewModel.swift
│   └── VeneraTVApp/                               # tvOS 17+ SwiftUI App Target (for Xcode)
│       ├── Info.plist
│       ├── App/
│       │   ├── RootTabView.swift
│       │   └── VeneraTVApp.swift
│       ├── Components/
│       │   ├── AsyncCachedImage.swift
│       │   ├── ComicCardView.swift
│       │   ├── JSDialogOverlayView.swift
│       │   └── TVFocusStyles.swift
│       └── Views/
│           ├── Bookshelf/
│           │   └── SourceBookshelfView.swift
│           ├── Detail/
│           │   ├── ComicDetailView.swift
│           │   └── CommentsView.swift
│           ├── Discover/
│           │   ├── CategoryBrowseView.swift
│           │   ├── CategoryComicsView.swift
│           │   └── DiscoverView.swift
│           ├── History/
│           │   └── HistoryView.swift
│           ├── Reader/
│           │   └── OnlineReaderView.swift
│           ├── Search/
│           │   ├── AggregatedSearchView.swift
│           │   └── SourceSearchResultView.swift
│           └── Settings/
│               ├── LANCompanionView.swift
│               ├── SettingsView.swift
│               └── SourceManagementView.swift
└── Tests/
    └── VeneraCoreTests/
        ├── ComicSourceParserAndManagerTests.swift
        ├── HTMLAndCryptoBridgeTests.swift
        ├── JSBridgeContractTests.swift
        └── ModelsTests.swift
```

---

## Building & Deploying on macOS (Xcode 15+ / 16+)

> **Build Environment Note**: This repository was authored in a Linux environment where Swift/Apple SDKs (`tvOS`, `JavaScriptCore`, `Network`, `CoreImage`, `SwiftUI`) are not installed. Package compilation, unit tests, and Xcode builds have **not** been executed on Linux and must be run on macOS.

### Prerequisites

- **macOS** with **Xcode 16.0+** (required for `swift-tools-version: 6.0` and Swift 6 language mode; the tvOS 17.0 SDK itself was introduced in Xcode 15+, while Xcode 16+ provides the Swift 6 toolchain).
- **Apple TV 4K** (tvOS 17.0+) paired over local Wi-Fi, or tvOS Simulator.
- An Apple ID (free personal account gives 7-day sideload signing; paid Apple Developer Program gives 1-year signing or TestFlight internal distribution).

### Step 1: Run `VeneraCore` Unit Tests on macOS

From the repository root on macOS:

```bash
swift test
```

Or run targeting a tvOS Simulator via `xcodebuild`:

```bash
xcodebuild test \
  -scheme VeneraCore \
  -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation)'
```

(`JSEngine.resolveInitScript` automatically resolves `Resources/init.js` from the repository root during `swift test`, or from `Bundle.main` in the app bundle.)

### Step 2: Create / Configure the tvOS App Target in Xcode

Because SPM library packages do not build `.app` bundles with tvOS `Info.plist` permissions directly:

1. Open Xcode and create a new **tvOS -> App** project (`VeneraTV`, Interface: **SwiftUI**, Language: **Swift**, Minimum Deployments: **tvOS 17.0**).
2. Add this `venera-tvos` folder as a **Local Swift Package Dependency** and link the **`VeneraCore`** library to the `VeneraTV` app target.
3. Add all Swift files under `Sources/VeneraTVApp/` to the `VeneraTV` app target (replacing Xcode's default template `App`/`ContentView` files).
4. Point the target's **Info.plist File** (`INFOPLIST_FILE`) to `Sources/VeneraTVApp/Info.plist` (which provides `NSLocalNetworkUsageDescription` and `NSAppTransportSecurity` with `NSAllowsLocalNetworking` so `LANCompanionServer` and online source requests work on tvOS).
5. Add `Resources/init.js` to **Build Phases -> Copy Bundle Resources** so `Bundle.main.url(forResource: "init", withExtension: "js")` resolves at runtime.
6. In **Signing & Capabilities**, select your Apple ID / Team and Bundle Identifier, connect your Apple TV 4K in **Window -> Devices and Simulators**, and press **Cmd + R** to deploy.

---

## Importing Comic Sources & Logging In

1. Launch **Venera tvOS** on Apple TV and go to **设置 -> 局域网扫码助手** (`LANCompanionView`), or choose **LAN QR** login inside **书架** (`SourceBookshelfView`).
2. Scan the QR code with your iPhone or Mac on the same Wi-Fi network.
3. Upload one or more `.js` Venera comic source plugins directly from your phone, or submit Cookies / `localStorage` JSON for WebView-based sources (`account.loginWithWebview`).
4. Sources using standard username/password login (`account.login`) can sign in directly on Apple TV and automatically re-authenticate via `retryZone` when `"Login expired"` occurs.

---

## Documentation

- [Architecture Overview](docs/ARCHITECTURE.md)
- [Comic Source Compatibility Guide](docs/SOURCE_COMPATIBILITY.md)
