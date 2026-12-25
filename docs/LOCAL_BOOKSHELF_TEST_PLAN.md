# 本地书架与 LAN 备份 · 自动化测试方案

> 适用分支：`favorites`（`76a182c` 之后的测试精简提交）
> 关联实现：`LocalBookshelfStore`、`LocalBookshelfDurableStore`（UserDefaults 镜像）、LAN 导入/导出路由与页面
> 证据规则沿用 [TESTING.md](TESTING.md)：**没有 CI 实跑记录和 `Executed N tests, with M failures` 日志行，不得写成 PASS**。本方案**不包含人工验收项**，全部以自动测试（L1 `swift test` + L3 无签名构建）作为通过依据。

---

## 1. 验收标准（全部由自动测试断言）

### 可靠性
1. 缓存文件被系统清理后，UserDefaults 镜像能恢复 **100% 已存 ID 且顺序不变**；条目先以占位形式返回（标题 = id、封面为空、`pendingHydrationIDs` 完整），可由 `updateSnapshot` 原地补全并落盘。
2. 缓存文件与镜像任一较新时，以 `updatedAt` 较新者为基准，较旧一侧在加载时自动修复；后续再清理任一侧仍可恢复。
3. 缓存文件损坏：有镜像则自动恢复并重写文件；无镜像则抛出 `persistenceError`，不静默清空。
4. 任何失败操作（超预算新增/导入、非法导入）**不修改**已有数据、镜像字节与导出结果；删除条目后可释放预算继续新增。
5. 镜像总字节 ≤ `300 KB`（`LocalBookshelfStore.durableByteLimit`）；5000 个 ID 的备份可完整往返且不触顶。
6. 同一备份重复合并导入结果幂等；50 个并发 `add` 在 actor 下无丢数据。

### 安全性
1. 无 token、错误 token、过期 token 的 LAN 导出与导入请求全部返回 `403`，且不产生任何写入。
2. 非法/注入型 `sourceKey`（`../evil`、`a/b`、含空格、空串）与重复/空白 ID 不会进入存储。
3. 导出备份字段严格为 `version / exportedAt / folders[{sourceKey, ids}]`，不包含标题、封面、副标题、标签、描述。
4. 非法 JSON 或结构错误的导入返回 `400`，store 保持原状。
5. 手机端页面只含一个 `<script>` 块；恶意 token 被 HTML 转义；新卡片 DOM id、按钮 handler、fetch 地址完整。
6. 既有 LAN 防护保持有效：会话 900s TTL、重启令牌失效、解析器 8 MB body 上限（由既有 `LANLifecycleWP10BTests` / `LANParserWP10ATests` 覆盖）。

### 功能性
1. 无 `favorites` 的启用源自动进入「本地书架」并占用一个文件夹；停用后文件夹隐藏、数据保留；重新启用后恢复。
2. 有 `favorites` 的源仍只走远程账号书架，不进入本地书架。
3. 详情页对无 `favorites` 源的收藏/取消写入本地书架并同步 `FavoriteStatusStore`；重新进入详情页读取正确状态。
4. 缓存被清理后，渐进补水会在后台把占位替换为源返回的标题/封面。
5. LAN 导入成功事件（`localBookshelfImported`）会触发已选中的本地书架重新加载；删除漫画源会级联清除其本地收藏文件夹与收藏标记。

---

## 2. 自动化测试清单（共 31 个相关用例）

### 2.1 Store / 持久化 / 并发（23 个，`Tests/VeneraCoreTests/LocalBookshelfStoreTests.swift`）

| 编号 | 测试方法 | 覆盖点 |
|---|---|---|
| R01 | `testAddRemoveAndReloadFromDisk` | 增删改查、按源隔离、缓存文件重载 |
| R02 | `testDurableMirrorWinsWhenNewerThanCacheFile` | 镜像较新时顺序优先、保留已有快照 |
| R03 | `testDurableMirrorKeysFollowFolderLifecycle` | 删空/删文件夹时镜像 key 同步清理 |
| R04 | `testUserDefaultsDurableStoreRoundTrip` | UserDefaults 适配器读写、删除、key 前缀 |
| R05 | `testUserDefaultsMirrorRestoresPurgedCacheFile` | 清缓存 → 占位 → `updateSnapshot` → 重载（合并原 InMemory 版断言） |
| R06 | `testExportBackupThenImportMergesAndPreservesSnapshots` | 合并导入、保留快照、**重复导入幂等** |
| R07 | `testImportBackupRespectsDurableBudget` | 导入超预算原子拒绝 |
| R08 | `testCacheFileNewerThanMirrorHealsStaleMirror` | 文件较新时回写镜像，再清缓存可恢复 |
| R09 | `testCorruptCacheFileRecoversFromMirror` | 损坏缓存自动恢复并重写文件 |
| R10 | `testCorruptCacheFileWithoutMirrorThrows` | 损坏且无镜像时显式报错 |
| R11 | `testFailedBudgetAddLeavesStateAndMirrorUnchangedAndRemoveFreesBudget` | 超预算新增原子性 + 删除释放预算 |
| R12 | `testImportDedupesAndTrimsIDsAndRejectsUnsafeSourceKeys` | 空白裁剪、去重、非法源 key 忽略 |
| R13 | `testFailedImportLeavesExistingStateUnchanged` | 非法导入不改已有数据 |
| R14 | `testExportBackupJSONContainsOnlyIDsAndFolderKeys` | 导出字段白名单 / 隐私最小化 |
| R15 | `testLargeBackupRoundTripStaysWithinBudget` | 5000 条 2 源容量与预算 |
| R16 | `testConcurrentAddsSerializeWithoutDataLoss` | 50 并发 add 无丢失 |
| F01 | `testBookshelfViewModelFallsBackToLocalBookshelf` | 无 favorites 源自动成夹、移出收藏 |
| F02 | `testDisabledSourceHidesLocalFolderAndDataReturnsWhenReenabled` | 停用隐藏 / 重启用恢复 |
| F03 | `testSourceWithFavoritesStaysInRemoteBookshelf` | 远程源与本地书架分流 |
| F04 | `testComicDetailViewModelTogglesLocalFavoriteAndLoadsState` | 详情页收藏/取消与持久化状态 |
| F05 | `testPlaceholdersHydrateFromSourceAfterCachePurge` | 清缓存后渐进补水集成 |
| F06 | `testHandleLocalBookshelfImportedRefreshesVisibleLocalBookshelf` | LAN 导入事件刷新本地书架 |
| F07 | `testDeleteSourceCascadesLocalFavoritesAndMarkers` | 删除源级联清理本地收藏与标记 |

> `F01`–`F07` 位于 `#if canImport(JavaScriptCore)` 条件块内，需 macOS / tvOS CI 环境执行；Linux 仅能做语法校验。

### 2.2 LAN 导入/导出路由（7 个，`Tests/VeneraCoreTests/LocalBookshelfLANBackupTests.swift`）

| 编号 | 测试方法 | 覆盖点 |
|---|---|---|
| S01 | `testExportReturnsBackupJSON` | `GET /api/local-bookshelf/export` 返回可用备份 JSON |
| S02 | `testImportMergesBackupAndKeepsSnapshots` | `POST /api/local-bookshelf/import` 合并导入并保留快照 |
| S03 | `testImportWithReplaceRemovesExistingFolders` | 替换导入清除备份外文件夹 |
| S04 | `testMissingTokenIsRejected` | 导出 + 导入无 token 均 403 且无写入 |
| S05 | `testExpiredTokenRejectsExport` | 过期 token 403（错误文案含 expired） |
| S06 | `testInvalidImportBodyReturns400` | 非法 JSON 返回 400 且 store 不变 |
| S07 | `testExportThenImportRoundTripOnFreshStore` | 跨设备导出→原样导入（含原始备份 body 兼容路径） |

### 2.3 LAN 手机页面渲染契约（1 个，`Tests/VeneraCoreTests/LANRendererWP10ATests.swift`）

| 编号 | 测试方法 | 覆盖点 |
|---|---|---|
| S08 | `testLocalBookshelfBackupSectionKeepsSingleScriptAndContract` | 单 `<script>`、恶意 token 转义、卡片 DOM id / handler / fetch URL |

### 2.4 复用的既有 LAN 安全测试

- `LANLifecycleWP10BTests`：会话 TTL、过期、重启换 token、停止会话拒绝。
- `LANParserWP10ATests` / `LANDownloadSecurityWP10CTests`：请求解析、8 MB body 上限、下载协议白名单。

---

## 3. 本轮测试精简记录（35 → 31：移除 7 个、新增 3 个自动化用例）

| 被移除用例 | 移除原因 | 覆盖迁移位置 |
|---|---|---|
| `testInMemoryStoreKeepsStateWithoutDisk` | 所有新用例均使用 `persistToDisk: false`，无独立逻辑 | 其余全部 store 用例 |
| `testDurableMirrorRestoresPurgedCacheFileAsPlaceholders` | 与 UserDefaults 版恢复用例重复 | 断言并入 `testUserDefaultsMirrorRestoresPurgedCacheFile`（占位形态 / updateSnapshot / 重载） |
| `testDurableMirrorBudgetRejectsNewEntries` | 循环逼近预算的弱断言，被更强用例取代 | `testFailedBudgetAddLeavesStateAndMirrorUnchangedAndRemoveFreesBudget`、`testImportBackupRespectsDurableBudget` |
| `testImportBackupReplaceRemovesOtherFoldersAndSkipsInvalidEntries` | 替换语义与非法 key 均已各有专测 | `testImportWithReplaceRemovesExistingFolders`、`testImportDedupesAndTrimsIDsAndRejectsUnsafeSourceKeys` |
| `testImportRequiresToken`（LAN） | 与导出缺 token 用例重复 | 合入 `testMissingTokenIsRejected`（同时验证导出/导入 403 + 无写入） |
| `testImportWithOnlyUnsafeSourceKeysReturns400AndLeavesStoreUnchanged`（LAN） | store 层已证非法 key 被忽略；路由层 400 已由非法 body 用例覆盖 | `testImportDedupesAndTrimsIDsAndRejectsUnsafeSourceKeys`、`testInvalidImportBodyReturns400` |
| `testImportAcceptsRawBackupBodyWithQueryToken`（LAN） | 非页面实际调用格式，兼容路径仍被覆盖 | `testExportThenImportRoundTripOnFreshStore` 直接 POST 导出 body |

## 4. 人工项 → 自动化替代（不设人工验收）

| 原手工检查 | 自动化替代 |
|---|---|
| 全新安装后本地文件夹列表 | F01 / F02：`BookshelfViewModel` 状态断言（文件夹列表、选中态、停用/启用） |
| 详情页收藏 → 重启后仍在 | F04 + R01 / R05（持久化重载与状态恢复） |
| 删除 Caches 文件后恢复 | R05 / R08 / R09 / F05 |
| LAN 导出/导入（合并与替换） | S01–S03 / S07 / S08 |
| 刷新二维码后旧 token 失效 | S05 + 既有 `LANLifecycleWP10BTests` |
| 删除源时级联清除本地收藏 | F07 |
| 有 `favorites` 的源行为不变 | F03 |
| 并发写入安全 | R16 |

**自动化边界（残余风险，不设人工补偿）**：SwiftUI 实际像素渲染与 tvOS 焦点动画没有 UI 自动化 target，本方案只断言 ViewModel 状态、store 行为与 LAN 页面 HTML/JS 契约；这是既有工程局限，记录为残余风险。

---

## 5. 执行方式与证据要求

```bash
# 聚焦执行（macOS）
swift test --filter LocalBookshelfStoreTests
swift test --filter LocalBookshelfLANBackupTests
swift test --filter LANRendererWP10ATests
# 全量
swift test
```

云验证入口：GitHub Actions → `Build tvOS App` → Run workflow（分支 `favorites`，`workflow_dispatch`）。通过判据：

1. `Swift Test (VeneraCore)` 的日志出现 `Executed <N> tests, with 0 failures`，且 `<N>` 不小于全量基线。
2. `Build Unsigned tvOS IPA` 成功（编译 `Sources/VeneraTVApp` 视图层与 `VeneraCore`）。
3. 记录 run id / head SHA 作为证据；未跑时一律视为 NOT_RUN。

### 当前证据状态

| 项 | 状态 | 说明 |
|---|---|---|
| 静态语法 `swiftc -parse` | ✅ 已执行 | 改动文件全部通过（本地，非 CI 结论） |
| store / 持久化 / 导入导出逻辑 | 本地可执行 runner 实跑通过 | 覆盖：UserDefaults 恢复+占位+补水、镜像自愈、损坏恢复、预算原子性与释放、导出去重/非法 key、幂等合并、5000 条容量、50 并发 add |
| LAN 页面渲染 / JS | 本地 stub 编译 + `node --check` 通过 | 单 `<script>`、契约、转义断言通过 |
| `swift test` 全量 | **NOT_RUN** | `favorites` 上含最新测试的提交尚未触发 CI；旧的 `51595747118` 对应 `2eb0764`，不包含本批用例 |
| `Build Unsigned tvOS IPA` | **NOT_RUN** | 同上 |

---

## 6. 相关文件

- 测试：`Tests/VeneraCoreTests/LocalBookshelfStoreTests.swift`、`Tests/VeneraCoreTests/LocalBookshelfLANBackupTests.swift`、`Tests/VeneraCoreTests/LANRendererWP10ATests.swift`
- 实现：`Sources/VeneraCore/Services/LocalBookshelfStore.swift`、`Sources/VeneraCore/Services/LocalBookshelfDurableStore.swift`、`Sources/VeneraCore/Services/LANCompanionServer.swift`、`Sources/VeneraCore/Services/LANCompanionPageRenderer.swift`
- 既有测试规则：`docs/TESTING.md`
