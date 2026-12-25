# Venera tvOS

Native **Swift 6 / SwiftUI** comic reader for **Apple TV (tvOS 18.0+)** that directly reuses existing Venera `.js` comic source plugins via `JavaScriptCore` and Venera's `assets/init.js` contract.

> **Online Edition**: Designed specifically for Apple TV living-room reading — no offline comic downloads, no WebDAV sync, and no in-app DNS override. Sources without account favorites get a local bookshelf (ID-only `UserDefaults` durable mirror, 300 KB budget, LAN JSON backup/restore).
>
> **App-level proxy is supported** (HTTP/HTTPS and SOCKS5, global default plus per-source `跟随全局` / `直连` / `使用代理` policy) — see [Proxy & Networking](#proxy--networking).

---

## Key Features

- **Venera `.js` Plugin Compatibility**: Executes community Venera comic source plugins using native `JavaScriptCore` (`JSEngine`) + `Resources/init.js` + Swift `SendMessageBridge` (`http`, `html` CSS selectors, `convert` crypto/encoding, `cookie`, `image` tile descrambling, `load_data`/`save_data`).
- **Discover, Categories & Rankings**: Browse each comic source's explore shelves, category tags (`fixed` / `random` / `dynamic`), dynamic option filters, and rankings (`DiscoverView`, `CategoryBrowseView`, `CategoryComicsView`).
- **Concurrent Aggregated Search**: Search across multiple enabled comic sources in parallel (`AggregatedSearchService` with `TaskGroup`) with per-source horizontal result shelves and single-source drilldown (`AggregatedSearchView`, `SourceSearchResultView`).
- **Per-Source Account Bookshelf**: Displays each comic source's own account-bound remote favorites (`SourceBookshelfView` + `BookshelfViewModel`), supporting password login (+ `retryZone` auto `reLogin` on `"Login expired"`), cookie validation, and single/multi-folder remote management.
- **Local Bookshelf for Sources Without Favorites**: Enabled sources that declare no `favorites` each occupy one folder in a local bookshelf (`LocalBookshelfStore`). Snapshots live in `Caches/VeneraTV/local_bookshelf.json`, backed by an ID-only `UserDefaults` durable mirror (300 KB budget) that survives cache purges, with progressive hydration and LAN JSON backup export/import.
- **Comic Details & Source Comments**: Full metadata, tag jumps, ordered flat/grouped chapters, account favorite picker, like/star rating, and paginated comments with replies/likes/votes (`ComicDetailView`, `CommentsView`).
- **Online Reader (tvOS 4K)**: Left-to-Right, Right-to-Left, and Vertical Webtoon modes (`OnlineReaderView` + `ReaderViewModel`) with Siri Remote navigation, Play/Pause HUD, sliding-window preloading (`index + 1 ... index + 3`), and `CGImageSource` downsampling (`ImageCacheService`).
- **LAN QR Code Companion (`LANCompanionServer`)**: Built-in `NWListener` HTTP server + `CIQRCodeGenerator` QR code (`LANCompanionView`) so you can upload `.js` source files or import Cookies/`localStorage` for WebView-login sources straight from your phone.

---

## Project Layout

```text
venera-tvos/
├── Package.swift                                  # Swift 6 SPM manifest (VeneraCore + VeneraCoreTests)
├── project.yml                                    # XcodeGen manifest (VeneraTV app + VeneraTVAppTests)
├── README.md
├── Resources/
│   └── init.js                                    # Verbatim copy of Venera assets/init.js (1525 lines)
├── docs/
│   ├── ARCHITECTURE.md                            # Layered Swift 6 architecture & runtime flows
│   ├── SOURCE_COMPATIBILITY.md                    # JSBridge & ComicSource API compatibility matrix
│   └── TESTING.md                                 # Test layers, how to run, CI coverage, NOT_RUN list
├── Sources/
│   ├── VeneraCore/                                # Swift 6 package library (macOS + tvOS)
│   │   ├── Models/                                # 17 files — public Sendable data & error models
│   │   │   ├── AccountModels.swift
│   │   │   ├── AppError.swift
│   │   │   ├── CategoryModels.swift
│   │   │   ├── Comic.swift
│   │   │   ├── ComicChapters.swift
│   │   │   ├── ComicDetails.swift
│   │   │   ├── ComicListDisplayModels.swift
│   │   │   ├── ComicSourceDescriptor.swift
│   │   │   ├── Comment.swift
│   │   │   ├── ExploreModels.swift
│   │   │   ├── FavoriteModels.swift
│   │   │   ├── HistoryItem.swift
│   │   │   ├── LocalBookshelfBackup.swift
│   │   │   ├── ProxyModels.swift
│   │   │   ├── ReaderModels.swift
│   │   │   ├── SearchModels.swift
│   │   │   └── VeneraStoragePaths.swift
│   │   ├── JSBridge/                              # 9 files — JavaScriptCore runtime & sendMessage handlers
│   │   │   ├── ArrayBufferBridge.swift
│   │   │   ├── CryptoBridge.swift
│   │   │   ├── HTMLDocumentBridge.swift
│   │   │   ├── ImageManipulationBridge.swift
│   │   │   ├── JSBridgeProtocols.swift
│   │   │   ├── JSEngine.swift
│   │   │   ├── JSNumericConversion.swift
│   │   │   ├── JSOperation.swift
│   │   │   └── SendMessageBridge.swift
│   │   ├── Sources/                               # 3 files — plugin parsing & lifecycle
│   │   │   ├── ComicSourceManager.swift
│   │   │   ├── ComicSourceParser.swift
│   │   │   └── FileSourceDataPersistence.swift
│   │   ├── Services/                              # 14 files — network, proxy, cookies, cache, history, LAN HTTP, local bookshelf
│   │   │   ├── AggregatedSearchService.swift
│   │   │   ├── ComicMetadataEnricher.swift
│   │   │   ├── CookieStore.swift
│   │   │   ├── FavoriteStatusStore.swift
│   │   │   ├── HistoryStore.swift
│   │   │   ├── ImageCacheService.swift
│   │   │   ├── LANCompanionHTTPParser.swift
│   │   │   ├── LANCompanionPageRenderer.swift
│   │   │   ├── LANCompanionServer.swift
│   │   │   ├── LANConnectionRegistry.swift
│   │   │   ├── LocalBookshelfDurableStore.swift
│   │   │   ├── LocalBookshelfStore.swift
│   │   │   ├── NetworkClient.swift
│   │   │   └── NetworkResourceLimit.swift
│   │   └── ViewModels/                            # 11 files — @MainActor @Observable ViewModels
│   │       ├── AppViewModel.swift
│   │       ├── BookshelfViewModel.swift
│   │       ├── CategoryRandomSelection.swift
│   │       ├── ComicDetailViewModel.swift
│   │       ├── CommentsViewModel.swift
│   │       ├── DiscoverViewModel.swift
│   │       ├── HistoryViewModel.swift
│   │       ├── ReaderViewModel.swift
│   │       ├── ReaderWindowPolicy.swift
│   │       ├── SearchViewModel.swift
│   │       └── SettingsViewModel.swift
│   └── VeneraTVApp/                               # 24 Swift files — tvOS 18+ SwiftUI App Target (Xcode only)
│       ├── Info.plist
│       ├── App/
│       │   ├── RootTabView.swift
│       │   ├── SplashView.swift
│       │   └── VeneraTVApp.swift
│       ├── Components/
│       │   ├── AsyncCachedImage.swift
│       │   ├── ComicCardView.swift
│       │   ├── JSDialogOverlayView.swift
│       │   ├── TVFocusStyles.swift
│       │   ├── TVPillSearchField.swift
│       │   └── TVWheelAdjustControl.swift
│       └── Views/
│           ├── Bookshelf/SourceBookshelfView.swift
│           ├── Detail/{ComicDetailView,CommentsView}.swift
│           ├── Discover/{CategoryBrowseView,CategoryComicsView,DiscoverView}.swift
│           ├── History/HistoryView.swift
│           ├── Reader/{OnlineReaderView,ReaderTimelinePreviewOverlay,TVReaderHardwareViews}.swift
│           ├── Search/{AggregatedSearchView,SourceSearchResultView}.swift
│           └── Settings/{LANCompanionView,SettingsView,SourceManagementView}.swift
└── Tests/
    ├── VeneraCoreTests/                           # 31 files / 35 XCTestCase / 279 test funcs (SwiftPM, macOS)
    │   └── …
    └── VeneraTVAppTests/                          # 1 file / 15 test funcs (XcodeGen hosted bundle, tvOS Simulator)
        └── TVLayoutTests.swift
```

---

## Building & Deploying on macOS (Xcode 15+ / 16+)

> **Build Environment Note**: This repository was authored in a Linux environment where Swift/Apple SDKs (`tvOS`, `JavaScriptCore`, `Network`, `CoreImage`, `SwiftUI`) are not installed. Package compilation, unit tests, and Xcode builds have **not** been executed on Linux and must be run on macOS.

### Prerequisites

- **macOS** with **Xcode 16.0+** (required for `swift-tools-version: 6.0`, Swift 6 language mode, and the tvOS 18.0 SDK).
- **Apple TV 4K** (tvOS 18.0+) paired over local Wi-Fi, or tvOS Simulator.
- An Apple ID (free personal account gives 7-day sideload signing; paid Apple Developer Program gives 1-year signing or TestFlight internal distribution).

### Step 1: Run the tests on macOS

The repository has **two** test layers. See [docs/TESTING.md](docs/TESTING.md) for the full matrix and the NOT_RUN list.

**L1 — `VeneraCore` unit tests (SwiftPM, macOS).** 31 files / 35 `XCTestCase` / 279 test functions:

```bash
swift test
```

Or focus a single class (this is what CI's `focused_filters` uses):

```bash
swift test --filter ReaderWindowPolicyWP09ATests
```

**L2 — App-layer tests (`VeneraTVAppTests`, tvOS Simulator).** 15 test functions covering `TVLayout` grid math:

```bash
xcodegen generate

xcodebuild test \
  -project VeneraTV.xcodeproj \
  -scheme VeneraTV \
  -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation)' \
  CODE_SIGNING_ALLOWED=NO
```

> **Why `VeneraTVAppTests` is not in `Package.swift`**: `Sources/VeneraTVApp` is **not** part of the SwiftPM package, so a `.testTarget` depending on it would break `swift test` for every agent. It is instead an XcodeGen hosted unit-test bundle (`TEST_HOST = VeneraTV.app`) declared in `project.yml`.

(`JSEngine.resolveInitScript` automatically resolves `Resources/init.js` from the repository root during `swift test`, or from `Bundle.main` in the app bundle.)

### Step 1b: What CI actually covers

| Job | Workflow | Covers |
|---|---|---|
| `Swift Test (VeneraCore)` | `build-tvos.yml` (push/PR) | L1, full `swift test` |
| `Build Unsigned tvOS IPA` | `build-tvos.yml` (push/PR) | L3, unsigned tvOS Release build + `init.js` presence |
| `tvOS Simulator Tests (App layer)` | `build-tvos.yml` (`workflow_dispatch` only) | L2, `VeneraTVAppTests` — **NOT_RUN, never executed** |
| `blocked-target` | `ci-agent.yml` | Only checks that the test target *exists*; runs **no** tvOS tests |

> **NOT_RUN items are listed in full in [docs/TESTING.md §4](docs/TESTING.md).** No compile, test, or device result in this repository may be reported as PASS without an actual execution record (local run or CI run: command + output/log).

### Step 2: Create / Configure the tvOS App Target in Xcode

Because SPM library packages do not build `.app` bundles with tvOS `Info.plist` permissions directly:

1. Open Xcode and create a new **tvOS -> App** project (`VeneraTV`, Interface: **SwiftUI**, Language: **Swift**, Minimum Deployments: **tvOS 18.0**).
2. Add this `venera-tvos` folder as a **Local Swift Package Dependency** and link the **`VeneraCore`** library to the `VeneraTV` app target.
3. Add all Swift files under `Sources/VeneraTVApp/` to the `VeneraTV` app target (replacing Xcode's default template `App`/`ContentView` files).
4. Point the target's **Info.plist File** (`INFOPLIST_FILE`) to `Sources/VeneraTVApp/Info.plist` (which provides `NSLocalNetworkUsageDescription` and `NSAppTransportSecurity` with `NSAllowsLocalNetworking` so `LANCompanionServer` and online source requests work on tvOS).
5. Add `Resources/init.js` to **Build Phases -> Copy Bundle Resources** so `Bundle.main.url(forResource: "init", withExtension: "js")` resolves at runtime.
6. In **Signing & Capabilities**, select your Apple ID / Team and Bundle Identifier, connect your Apple TV 4K in **Window -> Devices and Simulators**, and press **Cmd + R** to deploy.

---

## Proxy & Networking

The app talks to comic sources through `URLSession` only — there is no in-app DNS override and no traffic interception. An **app-level proxy** is supported:

| Piece | Where | Behaviour |
|---|---|---|
| `ProxyType` | `Sources/VeneraCore/Models/ProxyModels.swift` | `.http` (HTTP/HTTPS) and `.socks5` |
| `GlobalProxyConfiguration` | same file | `isEnabled`, `type`, `host`, `port`, optional `username`/`password`; `isEffectivelyActive` requires a non-empty host and a port in `1...65535` |
| `SourceProxyPolicy` | same file | Per-source override: `followGlobal` (default) / `direct` / `proxied` |
| `NetworkClient.configureProxy(globalConfig:perSourcePolicies:)` | `Sources/VeneraCore/Services/NetworkClient.swift` | Builds `URLSessionConfiguration.connectionProxyDictionary` and keeps a separate proxied vs. direct `URLSession` per policy |
| `SettingsViewModel` | `Sources/VeneraCore/ViewModels/SettingsViewModel.swift` | Persists config to `UserDefaults` under `venera.tvos.proxy.globalConfig` / `venera.tvos.proxy.perSourcePolicies`, then re-syncs `NetworkClient` |
| Settings UI | `Sources/VeneraTVApp/Views/Settings/SettingsView.swift` | 「设置 → 代理设置」: global toggle, protocol picker, host/port, credentials, and per-source policy rows |

Notes:

- Proxy credentials live in `UserDefaults` (not the Keychain). Treat a shared Apple TV accordingly.
- The proxy applies to source HTTP traffic. The **LAN companion server** (`NWListener`) is a local listener and is unaffected by proxy settings.
- Per-source `direct` is the escape hatch when a self-hosted source (LAN NAS: `lanraragi` / `komga` / `kavita`) must bypass the proxy.

### Network resource limits

Response bodies are capped by `NetworkResponseBudget` (`Sources/VeneraCore/Services/NetworkResourceLimit.swift`):
`javascript` 32 MiB, `image` 64 MiB, `lanSource` 16 MiB, `lanIndex` 16 MiB.
On the Apple path the counter is enforced **while bytes arrive**, so an over-limit body is never fully allocated.
The Linux/`FoundationNetworking` fallback reads the full body first — see the WP-08A item in [docs/TESTING.md §4.2](docs/TESTING.md).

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
- [Testing & Verification Guide](docs/TESTING.md) — test layers, how to run, CI coverage, full NOT_RUN list
- [WP-14 Release Checklist](docs/agent-handoff/WP-14-RELEASE-CHECKLIST.md)

---

## Release Notes — Required Security Notice

> **安全提示：请仅安装来自可信来源的漫画源插件（`.js`）。**
>
> 本版本尚未完成插件运行时隔离（WP-11B）。插件与 App 共享同一个 JavaScript 运行时、
> 同一个 `CookieStore` 与同一份本地存储（`cookies.json`、`${key}.data`、`history.json`）。
> 安装来路不明的插件可能导致你的 Cookie、账号会话或本地数据被读取或篡改。
> **只安装你信任的、来源可核实的插件。**
>
> 相关：私网 / 回环地址仍可作为源安装目标（`192.168.x.x`、`10.x.x.x`、`127.0.0.1` 等），
> 这是为局域网自建源有意保留的行为，同样要求只装可信来源。详见
> [docs/TESTING.md §4.2](docs/TESTING.md)。

This notice is **mandatory** while WP-11B is incomplete — see `docs/MODIFICATION_PLAN.md` WP-14 gate #3. Do not remove it from release notes.

---

## Known Limitations

The full, itemised list lives in [docs/TESTING.md §4](docs/TESTING.md). Highlights:

- No offline downloads, no WebDAV sync, no in-app DNS override. (The local bookshelf stores only comic IDs/title/cover metadata, not offline comic files.)
- `comic.archive` plugins are intentionally unsupported.
- Cancellation is transport-scoped: cancelling an aggregated search also cancels other in-flight JS HTTP tasks on the same transport (WP-07B).
- JS-side response-limit detection relies on the `VENERA_RESPONSE_LIMIT_EXCEEDED` substring, not a typed field (WP-08A).
- `ReaderWindowPolicy.imageRetentionRange` can overflow-trap for `count` near `Int.max`; the file header's "nothing traps" claim is overstated (TL-07, not fixed).
- Reader webtoon windowing, focus engine behaviour, and gesture/memory characteristics have **zero automated coverage** — they are real-device (WP-14) items only.
