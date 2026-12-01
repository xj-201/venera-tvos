# Venera `.js` Comic Source Compatibility Guide (tvOS)

This document details how Venera's JavaScript comic source plugins and `Resources/init.js` (copied verbatim from `/tmp/venera/assets/init.js`, 1519 newline-terminated lines / 1520 lines total) map onto **Venera tvOS** (`JavaScriptCore` + Swift 6).

---

## 1. Design Principle

Venera tvOS reuses existing Venera `.js` comic source plugins **without modifying the `.js` plugin contract**, while strictly focusing on **pure online reading and per-source account bookshelves**:

- **Supported directly**: All online browsing, search, details, chapter loading, image loading/descrambling hooks, comments, per-source account login/favorites, and per-source settings.
- **Adapted for tvOS**: `loginWithWebview`, `.js` plugin upload, and external URLs use a LAN QR Companion webpage (`LANCompanionServer` using `NWListener` + `CIQRCodeGenerator`) because tvOS does not provide `WKWebView` or a local file browser.
- **Intentionally omitted**: `comic.archive` offline downloads (`local.db`, `LocalManager`, `DownloadTask`), cross-source local bookshelves (`local_favorite.db`, `folder_sync`), WebDAV sync, and in-app proxy/DNS override UI.

---

## 2. `sendMessage` Native Bridge Contract (`Resources/init.js`)

Before evaluating `Resources/init.js`, `JSEngine` injects two globals into `JSContext`:
1. `appVersion` (`String`, configured via `JSRuntimeEnvironment.appVersion`, default `"1.6.0"`, read by `APP.version`)
2. `sendMessage(message)` (bridged by `SendMessageBridge`, returning either a synchronous `JSValue` or a native JS `Promise` created with `JSValue(newPromiseIn:)`)

### 2.1 Async vs Sync Dispatch

| `method` | Execution | JS Wrapper in `init.js` | tvOS Native Behavior |
|---|---|---|---|
| `http` | **Async (`Promise`)** | `Network.fetchBytes`, `Network.sendRequest`, `Network.get/post/put/patch/delete`, `fetch` | Delegated to `JSHTTPTransport` (`NetworkClient` via `URLSession`, system/router network only); returns `{ status, headers, body, error }`. When `bytes: true` (or `fetch`), `body` is a JS `ArrayBuffer` via `ArrayBufferBridge`. |
| `delay` | **Async (`Promise`)** | `setTimeout(callback, delay)`, `setInterval(callback, delay)` | Resolves after `time` milliseconds on `Task.sleep`. |
| `UI` (`showDialog`, `showInputDialog`, `showSelectDialog`) | **Async (`Promise`)** | `UI.showDialog`, `UI.showInputDialog`, `UI.showSelectDialog` | Delegated to `JSUIDelegate` (`AppViewModel` -> `JSDialogPromptView` tvOS SwiftUI sheets). |
| `UI` (`showMessage`, `launchUrl`, `showLoading`, `cancelLoading`) | Sync | `UI.showMessage`, `UI.launchUrl`, `UI.showLoading`, `UI.cancelLoading` | `showMessage` displays a tvOS toast banner; `launchUrl` surfaces URL guidance (since tvOS has no system browser); `showLoading`/`cancelLoading` update `AppViewModel.activeJSLoadingCount`. |
| `convert` | Sync | `Convert.*` | Implemented in `CryptoBridge`: UTF-8, GBK/GB18030 (`CoreFoundation`), Base64, MD5, SHA1/256/512, HMAC (binary or hex string via `isString`), unpadded AES (`ecb`, `cbc`, `cfb`, `ofb`), and RSA PKCS#1 decrypt (`rsa`, supporting PKCS#1 and PKCS#8 DER). (`Convert.hexEncode` executes directly in `init.js`.) |
| `html` | Sync | `HtmlDocument`, `HtmlElement`, `HtmlNode` | Implemented in `HTMLDocumentBridge` (`HTMLDocumentStore` bounded to 8 documents, `HTMLParserEngine`, `CSSSelectorEngine`) supporting `querySelector`, `querySelectorAll`, `getElementById`, DOM traversal, attributes, text, `innerHTML`, and node inspection. |
| `cookie` | Sync (`get` awaited safely) | `Network.setCookies`, `Network.getCookies`, `Network.deleteCookies` | Delegated to `JSCookieTransport` (`CookieStore`, backed by `HTTPCookieStorage` + `cookies.json`). Empty cookie domains fall back to the request URL host. |
| `load_data` / `save_data` / `delete_data` | Sync | `ComicSource.prototype.loadData` / `saveData` / `deleteData` | Delegated to `SourceDataPersistence` (`FileSourceDataPersistence` storing `${key}.data`). `save_data` rejects `data_key == "setting"` (matching Venera). |
| `load_setting` | Sync | `ComicSource.prototype.loadSetting(key)` | Reads persisted value in `${key}.data["settings"]`, falling back to `settings[key].default`. |
| `isLogged` | Sync | `ComicSource.prototype.isLogged` getter | Returns `true` when `data["account"] != null`. |
| `random` | Sync | `randomInt(min, max)`, `randomDouble(min, max)` | Native random number generation (`int` or `double`). |
| `uuid` | Sync | `createUuid()` | Generates a fresh UUID string per call. |
| `log` | Sync | `log(level, title, content)`, `console.log/warn/error` | Routes structured logs (`info`, `warning`, `error`) to `JSLogDelegate`. |
| `getLocale` | Sync | `APP.locale`, `ComicSource.prototype.translate` | Returns `languageCode_countryCode` (e.g., `zh_CN`, `en_US`) via `JSRuntimeEnvironment.localeProvider`. |
| `getPlatform` | Sync | `APP.platform` | Returns `JSRuntimeEnvironment.defaultPlatform`: `"ios"` on tvOS/iOS (matching `init.js`'s documented `"android" | "ios" | "windows" | "macos" | "linux"` values for plugin compatibility), `"macos"` on macOS, and `"linux"` on Linux. |
| `setClipboard` / `getClipboard` | Async (`Promise`) | `setClipboard`, `getClipboard` | tvOS lacks `UIPasteboard`; `setClipboardText` displays the text via toast notification and `getClipboardText` returns `nil`. |
| `compute` | Async (`Promise`) | `compute(func, ...args)` | Evaluates `func` in an isolated background `JSContext` loaded with `init.js`. |
| `image` | Sync | `Image` (`copyRange`, `copyAndRotate90`, `fillImageAt`, `fillImageRangeAt`, `width`, `height`, `empty`) | Implemented by `ImageManipulationBridge` (`PixelImageBuffer` + CoreGraphics/ImageIO) for `comic.onImageLoad.modifyImage` tile descrambling. |

### 2.2 Known `init.js` Edge Cases Preserved in tvOS

1. **`HtmlNode.toElement()` method key**: `Resources/init.js` line 973 sends `function: "node_toElement"` (camelCase), while Venera's Dart engine checked `"node_to_element"`. `SendMessageBridge` accepts both `"node_toElement"` and `"node_to_element"`.
2. **ES6 `Map` vs plain `{}` for `tags`, `chapters`, and `loadFolders`**: `Resources/init.js` lines 1039–1040 allow JS `Map` instances as well as plain objects. `ArrayBufferBridge.orderedEntries(of:)` extracts insertion-ordered entries from both `Map` (`Array.from(m.entries())`) and plain JS objects (`Object.keys`).
3. **Plain JS arrays vs binary `ArrayBuffer` payloads**: `ArrayBufferBridge.isBinaryValue(_:)` distinguishes `ArrayBuffer`/`TypedArray`/`DataView` from plain JS arrays (`[1, 2, 3]` or `[true, false]`), ensuring plain JS arrays serialize as JSON in HTTP bodies while binary buffers remain raw bytes.
4. **`Convert.encryptAesOfb` / `decryptAesOfb`**: `Resources/init.js` lines 301–327 omit an `iv` parameter (`{ type: "aes-ofb", value, key, blockSize, isEncode }`), handled cleanly in `CryptoBridge` with zero-IV fallback when `iv` is absent.
5. **`Network.get(url, headers, extra)` in `init.js` line 523**: `init.js` forwards `(method: 'GET', url, headers, extra)` into `sendRequest`'s 4th parameter (`data`), leaving `extra` undefined; `SendMessageBridge` handles both forms gracefully.

---

## 3. `ComicSource` JS Plugin API Support Matrix

| Section | JS Properties / Methods | tvOS Status | Mapped `VeneraCore/Models` Type(s) |
|---|---|---|---|
| **Metadata** | `name`, `key` (`^[a-zA-Z0-9_]+$`), `version`, `minAppVersion`, `url`, `init()`, `translation` | **Supported** | `ComicSourceDescriptor` |
| **Account** | `account.login(account, pwd)` | **Supported** (+ auto `reLogin` on `"Login expired"`) | `AccountConfigDescriptor`, `AccountAuthState` |
| **Account** | `account.loginWithCookies` (`fields`, `validate`) | **Supported** (tvOS form + LAN QR import) | `AccountConfigDescriptor`, `StoredCookie` |
| **Account** | `account.loginWithWebview` (`url`, `checkStatus`, `onLoginSuccess`) | **Adapted** (LAN QR companion imports cookies + `_localStorage`, triggers `onLoginSuccess`) | `LANCompanionSessionInfo`, `WebviewSessionImportPayload` |
| **Account** | `account.logout`, `account.registerWebsite` | **Supported** (`registerWebsite` shown as URL hint) | `AccountConfigDescriptor` |
| **Favorites** | `favorites.multiFolder`, `loadFolders(comicId?)`, `loadComics(page, folder)`, `loadNext(next, folder)`, `addOrDelFavorite`, `addFolder`, `deleteFolder`, `allFavoritesId`, `isOldToNewSort`, `singleFolderForSingleComic` | **Supported** (per-source account bookshelf + `retryZone` auto `reLogin`) | `FavoriteConfig`, `FavoriteFolder`, `FavoriteFoldersResult` |
| **Explore** | `explore[]` (`singlePageWithMultiPart`, `multiPartPage`, `multiPageComicList` via `load`/`loadNext`, `mixed`) | **Supported** | `ExplorePageDescriptor`, `ExplorePageType`, `ExplorePart`, `ExplorePageContent` |
| **Category** | `category` (`fixed`, `random`, `dynamic`, legacy & new item formats, `enableRankingPage`) | **Supported** | `CategoryPageData`, `CategoryPart`, `CategoryItem`, `PageJumpTarget` |
| **Category Comics** | `categoryComics` (`load`, `optionList`, `optionLoader`, `ranking.load` / `ranking.loadWithNext`) | **Supported** | `CategoryOptionGroup`, `RankingDescriptor`, `ComicPageResult` |
| **Search** | `search` (`load`, `loadNext`, `optionList` `select`/`multi-select`/`dropdown`, `enableTagsSuggestions`, `onTagSuggestionSelected`) | **Supported** (single-source + concurrent aggregated search) | `SearchSourceDescriptor`, `SearchOptionGroup`, `AggregatedSearchGroup` |
| **Comic Details** | `comic.loadInfo(id)`, `idMatch`, `link`, `onClickTag`, `enableTagsTranslate`, `loadThumbnails`, `onThumbnailLoad` | **Supported** | `ComicDetails`, `ComicChapters`, `ComicTagGroup`, `PageJumpTarget` |
| **Reader** | `comic.loadEp(id, epId)`, `comic.onImageLoad(url, comicId, epId)` (`headers`, `method`, `data`, `onResponse`, `modifyImage`, `onLoadFailed`) | **Supported** (pure online streaming + bounded cache) | `ReaderPage`, `ImageLoadingConfig`, `ReadingMode` |
| **Interactions & Comments** | `comic.loadComments`, `sendComment`, `loadChapterComments`, `sendChapterComment`, `likeComic`, `likeComment`, `voteComment`, `starRating` | **Supported** (+ auto `reLogin` on comment send) | `Comment`, `CommentPageResult`, `CommentVoteStatus` |
| **Settings** | `settings` (`select`, `switch`, `input`, `callback`, dynamic getter `settings`) | **Supported** | `SourceSettingItem`, `SourceSettingType`, `SourceSettingValue` |
| **Offline Archive** | `comic.archive` (`getArchives`, `getDownloadUrl`) | **Omitted** (pure online reader constraint) | — |

---

## 4. `retryZone` & `"Login expired"` Auto Re-Login

Matching Venera's `ComicSourceParser`, calls under `favorites.*` (and `sendComment` / `sendChapterComment`) execute inside `ComicSourceParser.retryZone`:
1. If `!isLogged`, throw `AppError.notLoggedIn(sourceKey:)`.
2. Execute the JS plugin method.
3. If the thrown error matches `AppError.isLoginExpired` (contains `"Login expired"`) and password credentials are saved (`savedPasswordCredentials` in `SourceDataPersistence`):
   - Automatically call `reLogin(sourceKey:)` (`account.login(username, password)`).
   - If re-login succeeds, retry the original operation once.
   - If re-login fails, throw `AppError.reLoginFailed(sourceKey:reason:)`.

---

## 5. tvOS-Specific Source Authoring Notes

1. **`APP.platform` compatibility**: `JSRuntimeEnvironment.defaultPlatform` reports `"ios"` on tvOS so plugins checking `APP.platform === "ios"` work unmodified.
2. **`loginWithWebview` on tvOS**: Since Apple TV has no `WKWebView`, `account.loginWithWebview.checkStatus(url, title)` cannot run inside an embedded browser. Instead, users scan the tvOS LAN QR code on their phone/desktop browser, sign in on the target site, and submit Cookies / `localStorage` JSON on the LAN companion page; `ComicSourceParser.importWebviewSession` stores cookies + `_localStorage`, marks the session logged in, and invokes `account.loginWithWebview.onLoginSuccess()` if defined.
3. **`Image` Tile Descrambling (`modifyImage`)**: Always use the `Image` API (`copyRange`, `copyAndRotate90`, `fillImageAt`, `fillImageRangeAt`, `Image.empty`) rather than DOM `<canvas>`, since JavaScriptCore has no HTML5 Canvas.
4. **Pure Online Constraints**: Do not rely on `comic.archive`, `local_favorite.db`, WebDAV settings, or custom proxy injection inside JS plugins.
