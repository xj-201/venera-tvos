# 插件隔离迁移与回滚设计（WP-11A 交付）

- 状态：Proposed（设计稿；**D-002 已于 2026-12-13 确认为 R（不迁移，用户重登），迁移路径已废止**，第 4 节仅作历史与回退参考）
- 日期：2026-12-12
- 基线提交：`62bc3573ab7cfec8ddaeb82867c5c5adc9b7a8d3`
- **发布列车**：**本轮发布不含 WP-11B（D-C2）。本文档获批不等于进入本轮发布列车。**
- 关联：[`docs/adr/0001-plugin-runtime-isolation.md`](adr/0001-plugin-runtime-isolation.md)（下称 ADR）
- 适用卡片：WP-11B3（Cookie 隔离落地）、WP-11B4（D-002 执行与全量验证）
- 维护约定：WP-11B4 完成时**必须**把本文档“执行结果”章节改写为实测结果；本稿中的数值、路径、状态 schema 均为待实现规格，不是已实现事实。

---

## 0. 结论摘要

1. **真正需要 D-002 决策的旧数据只有 Cookie。** 插件脚本、`<key>.data`（含 settings、account、`_localStorage`）、禁用/排序元数据都已按文件或按 key 隔离，隔离改造不改变它们的格式与读取路径。
2. 旧 `cookies.json` 是全局单 jar，隔离后不再被读取；其中的登录态**不会自动出现**在任何源的新 jar 中。
3. 候选方案：
   - **M（迁移）**：把旧 Cookie 按域归属复制进各源 jar；
   - **R（重登）**：不复制，旧文件只读保留，把相关源标记为“需重新登录”并显式提示；
   - **H（混合）**：只迁移“域唯一归属”的高置信 Cookie，其余走 R。
4. **推荐 R**；当产品无法接受“Cookie/WebView 登录源升级后需重登”的投诉量时改选 H，不建议 M。理由与条件见第 4 节。
5. 无论选哪个方案，**旧 `cookies.json` 永不原地改写、永不自动删除**；代码回滚只需 revert，不需要数据反向转换。
6. 迁移（若选择 M/H）必须是：执行前备份、严格预检、逐项归属、原子写、可校验、可重跑、可恢复、失败不破坏旧数据。

---

## 1. 现状数据清单（基线 `62bc357` 证据）

应用可写根目录由 `VeneraStoragePaths.appStorageDirectory()` 决定：tvOS 上是 `Library/Caches/VeneraTV`，其它平台是 Application Support（`Sources/VeneraCore/Models/VeneraStoragePaths.swift:9-20`）。以下路径均相对于该目录。

| 数据 | 路径 / 格式 | 是否按源隔离 | 现状读写方 | 隔离后的变化 |
|---|---|---|---|---|
| 插件脚本 | `comic_source/<fileName>.js`（文本） | 文件独立，但 key 是脚本内容的一部分 | `ComicSourceManager.loadAll` 扫描目录（`ComicSourceManager.swift:69-131`） | 不变 |
| 源数据（data/settings/account/_localStorage） | `comic_source/<sanitizedKey>.data`，JSON 对象；格式 `{"settings": {...}, "account": [...], "_authKind": "...", "_localStorage": {...}, <插件自定义键>: ...}` | **是**：文件按 key 分片（`FileSourceDataPersistence.swift:18-22`）；但 key 来自 JS 消息，可跨源指定 | `FileSourceDataPersistence`（`loadData`/`saveData`/`deleteData`/`saveSetting`/`loadSetting`/`isLoggedIn`/`authState`） | 隔离改变的是“谁可以指定 key”，文件格式与位置不变 |
| 密码凭据 | `<key>.data["account"] = [username, password]`（`FileSourceDataPersistence.savePasswordCredentials`，基线 `:171-179`） | 是 | `reLogin` 路径读取 | 不变；R 方案下自动重登仍可用 |
| WebView 会话标记 | `<key>.data["_authKind"] = "webview"` 与 `["_localStorage"]`（`:142-156`） | 是 | Settings/登录流程 | 本地数据保留；配套 Cookie 在全局 jar，隔离后不可见 → D-002 |
| 认证方式标记 | `<key>.data["_authKind"] ∈ {"cookies", "webview"}` | 是 | `authState`（`:142-156`） | 决定 R 方案需要提示哪些源 |
| 登录判定 | `<key>.data` 中存在 `account` 键（`:133-140`） | 是 | `ComicSourceManager.isLoggedIn`（非隔离，直接读持久化） | R 方案必须处理“文件说已登录、jar 为空”的不一致（见 4.2） |
| **Cookie** | `cookies.json`：裸 `[StoredCookie]` 数组，`JSONEncoder` ISO8601 + prettyPrinted + sortedKeys（`CookieStore.swift:261-269`） | **否**：所有源、所有域一个文件 | `CookieStore`（默认 `appStorageDirectory()/cookies.json`，`CookieStore.swift:26-36`）；`NetworkClient` 与 Bridge 共用；`HTTPCookieStorage.shared` 同步镜像 | **隔离后不再读取**；拆为每源 jar → D-002 唯一对象 |
| 禁用源 | `comic_source/disabled_sources.json`（`ComicSourceManager.swift:360`） | 全局元数据（按 key 列表） | Manager | 不变 |
| 源排序 | `comic_source/source_order.json`（`:364`） | 全局元数据 | Manager | 不变 |
| 历史/收藏/图片缓存 | 独立文件，条目带 sourceKey | 逻辑按源 | HistoryStore/FavoriteStatusStore/ImageCacheService | 不变 |

### 1.1 旧 Cookie 文件的关键事实

1. **没有任何来源归属字段**。`StoredCookie` 只有 `name/value/domain/path/expires/maxAge/isSecure/isHTTPOnly/hostOnly`（`Sources/VeneraCore/Models/AccountModels.swift`），无法直接回答“这条 Cookie 属于哪个源”。
2. **`hostOnly` 是 WP-02 新增字段**；更早文件缺该字段时解码为 `false`（`AccountModels.swift:120-133` 注释）。迁移必须保留该兼容语义，不能把旧 Cookie 一律当 domain cookie 或一律当 host-only。
3. **损坏文件被静默当作空**：`CookieStore.loadFromDiskLocked` 用 `try?` 解码，失败即返回（`CookieStore.swift:240-262`）。迁移**不能**复用这条路径判断“有没有旧 Cookie”，必须自己严格解码并区分“文件不存在 / 文件为空 / JSON 损坏 / schema 未知”。
4. **Cookie 值可能是敏感凭据**；任何日志、诊断、错误消息、测试快照都不得输出 `name`/`value` 之外的 `value` 原文。测试用固定假值。
5. **旧文件只被 CookieStore 读写**（`AppViewModel.swift:106-110` 构造唯一 `CookieStore`）。隔离后不存在第二个读取方，因此“保留但不再读取”是安全的。
6. **系统存储不是真值**：`HTTPCookieStorage.shared` 可能包含非插件 Cookie（系统/其它组件），且可被系统清理。迁移数据源只能是 `cookies.json`，不得从系统存储反推。

### 1.2 为什么 `<key>.data` 不需要迁移

- `FileSourceDataPersistence` 的数据文件路径由 sourceKey 直接决定；隔离后 Bridge 用原生 sourceKey 调用同一个 persistence，同一文件、同一 JSON 结构、同一编码（sortedKeys、原子写）。
- settings 仍存于 `map["settings"]`，account 仍为数组，`_localStorage` 原样保留。
- 唯一的行为变化是“跨源 key 被拒绝”，不会影响源访问自己的文件。
- 因此 D-002 的迁移范围可以缩小到 Cookie 一件事；迁移文档无需设计 `.data` 的格式迁移或备份（但仍应在升级前对 `.data` 做整体备份，见 5.2，作为通用保险）。

---

## 2. 目标数据布局（隔离后）

```text
<VeneraStoragePaths.appStorageDirectory()>/            # tvOS: Library/Caches/VeneraTV
├── cookies.json                                       # 旧全局 jar：只读保留（升级前的内容，永不改写）
├── cookies.legacy-backup-<ISO8601>.json               # 如选择 M/H：字节级备份，与旧文件同内容
├── plugin_cookie_realms.json                          # 域授权 realm 清单（插件不可写；ADR 2.6）
├── plugin_isolation_state.json                        # 迁移/降级状态机（单点定义见 §4.1；ADR §2.6 目录树只引用本节）
├── plugin_cookies/
│   ├── <sourceKey>.json                               # 每源 jar，裸 [StoredCookie]，格式同旧 cookies.json
│   └── ...
└── comic_source/
    ├── <fileName>.js
    ├── <sanitizedKey>.data                            # 格式不变
    ├── disabled_sources.json
    └── source_order.json
```

规则：

1. 每源 jar 由独立 `CookieStore` 实例承载，构造参数 `httpCookieStorage: nil`（避免插件 Cookie 再次汇入 `HTTPCookieStorage.shared`；`CookieStore.init` 已支持该参数，`CookieStore.swift:22-36`）。
2. jar 文件编码与旧文件完全一致（`[StoredCookie]`、ISO8601、prettyPrinted + sortedKeys、`.atomic`，与 `CookieStore.persistToDiskLocked` 的 `[.prettyPrinted, .sortedKeys]` 配置一致，`CookieStore.swift:261-269`），便于人工排查和回滚工具复用；字段顺序与缩进必须逐字节一致，迁移校验按同一 encoder 配置比较。
3. `plugin_isolation_state.json`、`plugin_cookie_realms.json` 必须使用 `.atomic` 写；读取时若 `schemaVersion` 高于本版本支持值，**只读不写**并按“未迁移”处理（见 5.9）。
4. 文件名中的 sourceKey 必须走现有 `FileSourceDataPersistence` 的 sanitize 规则（`/`→`_`、`..`→`_`）；另需在 `isValidSourceKey` 处继续保证 key 字符集安全（B2 不改变校验；若校验规则允许 `:` 等字符，B3 需用同一 sanitize 函数并补测试）。

---

## 3. D-002 的两个原始选项

`docs/agent-handoff/DECISIONS.md` D-002 原始表述为“旧数据迁移 vs 强制重登”。本文将其展开为可执行方案：

- **M = 迁移旧 Cookie 到每源 jar**；
- **R = 不迁移，要求相关源重新登录**；
- **H = 仅迁移高置信归属，其余重登**（M 与 R 的组合，属于对 D-002 的细化，不改变“是否迁移”的本质）。

### 3.1 方案 M：迁移

#### 归属算法（必须在 B4 实现并测试）

输入：

- 旧 `cookies.json` 严格解码得到的 `[StoredCookie]`；
- 当前已安装源描述符列表：`ComicSourceDescriptor.key`（`ComicSourceDescriptor.swift:93`）、`url`（`:97`）、`linkHandler.domains`（`:113`；`SourceLinkHandlerDescriptor.domains` 定义于 `:78-80`）。描述符在 `loadAll` 解析后可用；**禁用源也在目录中**，其 `.js` 仍参与解析，因此也会成为候选。

对每条 Cookie：

1. 规范化：`domain` 去前导 `.`，小写；`hostOnly` 按解码值（缺省 false）；忽略已过期（`expires <= now`）与空 name。
2. 计算该 Cookie 的“适用主机集合”：host-only → 仅 `domain` 本身；domain cookie → `domain` 及其所有子域。
3. 候选源 = 描述符主域（`url.host` 的可注册域，若可计算）等于 Cookie 的 `domain`（或 Cookie 为 domain cookie 且 `url.host` 是其子域）的源；同时 `linkHandler.domains` 命中的源也作为候选。
4. 判定：
   - 候选恰好 1 个 → **迁移**到该源 jar；
   - 候选 ≥ 2 个 → **跳过**，记录 `ambiguous`（域：源列表；不记录值）；
   - 候选 0 个 → **跳过**，记录 `orphan`；
   - `domain` 是公共后缀（复用 `CookieStore.defaultPublicSuffixValidator` 语义）→ **跳过**，记录 `publicSuffix`。
5. 归属结果只依赖描述符与 Cookie 域，不依赖源“是否登录过”，避免把 A 的会话塞给 B。

#### 为什么不做“猜测式迁移”

- 同一个域可能被多个源使用（镜像源、同站不同语言源）；把 Cookie 复制给多个源等于**未经用户授权扩大凭据暴露面**，违反 D-001。
- 无法归属就跳过是唯一安全默认；跳过的 Cookie 仍留在旧文件，用户可回退。

#### 写入

- 按目标源分组；每个 jar 一次性构造完整 `[StoredCookie]` 后原子写。
- 若目标 jar 已存在（重跑/用户已登录新会话），按 `(name, domain, path)` 去重；**已存在项优先保留**，迁移项不覆盖新会话。这样重跑不重复、不打断升级期间的新登录。
- 不写入 `HTTPCookieStorage.shared`（构造 jar 时 `httpCookieStorage: nil`）。

#### 完整性校验

- 重新读取每个 jar 并严格解码，断言条目数与本次写入集合一致、无 `domain` 空值、无本次未归属源的域；
- 汇总计数：`legacyCount == migrated + skipped + expired`（允许因去重产生的 `duplicate` 计数，需在状态中单列）；
- 校验失败 → 状态 `failed`，**不标记 committed**，旧文件未动，jar 可丢弃重试。

#### 优点 / 缺点

- 优点：Cookie 登录源的升级体验最好，无用户操作。
- 缺点：归属不可能 100% 正确；错误归属 = 凭据跨源可见（安全风险）；需要备份/预检/校验/恢复一整套工程；测试矩阵大；且“domain cookie 适用多个源”天然无法安全迁移。

### 3.2 方案 R：不迁移，显式重登

#### 行为规格

1. 不读取、不复制、不删除旧 `cookies.json`；保留为只读历史文件。
2. 首次启动到隔离版本时，创建 `plugin_isolation_state.json`，`strategy = "reLogin"`，并把满足下列条件的源写入 `requiresReLogin`：
   - 源已安装；且
   - `<key>.data["_authKind"] ∈ {"cookies", "webview"}`；或
   - `<key>.data` 有 `account` 但 `_authKind` 缺失（保守视为 Cookie/WebView 登录来源不明）。
3. **不修改 `.data`**。`requiresReLogin` 作为状态文件覆盖层（overlay）：
   - `FileSourceDataPersistence.authState`/`isLoggedIn` 在 B4 中增加“状态文件覆盖”分支（属 B4 的 migration logic 范围），对 `requiresReLogin` 中的 key 返回 `.loggedOut`/`false`，但**保留**文件内 `account`、`_localStorage`、settings。
   - 用户在该源成功完成任意登录流程（插件 `login`/`reLogin` 成功，Cookie 校验 `validateCookies` 成功，或 LAN/WebView 导入成功）后，B4 从 `requiresReLogin` 移除该 key；随后 `authState` 恢复由 `.data` 决定。
   - 若产品要求“不改变 authState 代码路径”，替代实现是在 `.data` 写 `"_isolationAuthReset": true` 标记并在读取时忽略 account；两种都必须在 P-2 中确认，默认推荐 overlay（零数据改写、完全可回滚）。
4. UI 必须显式提示：“插件隔离升级后，Cookie/网页登录状态需要重新登录”，并在源管理页对应源上显示“需重新登录”。**不得**静默把源显示为已登录却让请求匿名失败，也不得静默清空 `_localStorage`。
5. 密码源（`account` 为 `[user, pass]`、`_authKind` 为 `password` 或缺失但可 `reLogin`）不受影响：既有 `reLogin` 会自动重登，登录成功后写回自己的新 jar。

#### 优点 / 缺点

- 优点：无错误归属风险；工程与测试量最小；旧数据零改写；回滚最简单；与 cookie 新 jar 的权限最小化一致。
- 缺点：Cookie/WebView 登录用户升级后必须重登一次；需要 UI 与文案；对“只支持 WebView 登录且用户无法轻易重登”的源体验差。

### 3.3 方案 H：混合（高置信迁移 + 其余重登）

- 只迁移第 3.1 节判定为“候选恰好 1 个”且 `hostOnly == false`（或 host-only 但域与唯一源主域完全相等）的 Cookie；其余全部走 R 的提示。
- 优点：兼顾体验与风险；把“归属不明”全部留给用户重新登录。
- 缺点：两套路径都要实现与测试；用户会看到“部分源已登录、部分需重登”的不一致；仍需 M 的全部迁移工程（备份/预检/校验/恢复），只是归属集合更小。
- 适用条件：产品能给出“高置信”的可接受定义，且技术负责人接受两套路径的长期维护成本。

### 3.4 对比表

| 维度 | M 全量迁移 | R 重登 | H 高置信迁移 + 重登 |
|---|---|---|---|
| 错误归属导致的凭据跨源暴露 | 可能（多源同域时若误判） | 无 | 低（仅唯一归属） |
| Cookie/WebView 用户升级体验 | 最好 | 最差（需重登） | 中 |
| 密码用户 | 无影响 | 无影响 | 无影响 |
| 旧数据改写 | 不改（只读 + 新文件） | 不改 | 不改 |
| 实现工作量（B4） | 大：备份/预检/归属/去重/校验/恢复 + 迁移 UI | 小：状态 overlay + 提示 UI + 测试 | 中大：M 的工程 + R 的提示 |
| 测试矩阵 | M1–M7、M9 + 攻击矩阵复跑 | M1、M7、M8、M9 + 攻击矩阵 | M1–M7、M9 |
| 新增 UI 需求 | 迁移状态/结果/失败重试 | 需重登标记/提示 | 两者都要 |
| 回滚复杂度 | 中（jar 可删，旧文件未动） | 低（删状态即回到旧行为） | 中 |
| 发布风险 | 归属错误难在测试外发现 | 用户投诉/流失 | 介于两者 |
| 与 D-001 权限最小化的一致性 | 需额外论证 | 强 | 较强 |

### 3.5 推荐

**推荐 R（重登），并把旧文件与备份机制保留为后续可升级路径。**

理由：

1. **安全性优先**：旧 Cookie 无来源字段，任何迁移都是基于域的猜测；把凭据复制给错误源属于不可接受的安全回归，而 R 不引入新暴露面。
2. **可逆性最好**：R 不修改任何旧数据、不产生新格式依赖；回滚只需 revert 代码 + 删除状态文件。
3. **工程与发布节奏**：D-002 是当前关键路径；R 让 B4 聚焦“隔离正确性 + 全攻击矩阵 + 性能证据”，而不是在无归属信息上做启发式迁移。
4. **用户规模可控**：受影响的是 `_authKind ∈ {cookies, webview}` 的源；密码源照常自动重登；产品可通过文案与设置页降低冲击。
5. **仍保留升级到 H 的空间**：若上线后投诉集中，可在后续版本用同一份预留旧文件做“高置信迁移”，无需回滚 R。

**改选 H 的条件（由产品负责人判断）**：如果数据显示 Cookie/WebView 登录是主要登录方式，且重登流失不可接受，则在以下前提下选 H——只迁移唯一归属且非多源共享域的 Cookie，其余一律重登，且迁移前必须完成 5.2–5.8 全部机制与 M1–M7 测试。

**不建议 M**：除非能证明每个安装实例中同一域只被一个源使用（当前描述符模型无法保证），否则全量迁移的安全性无法成立。

> 本节保留为历史记录。**`DECISIONS.md` 已于 2026-12-13 确认 D-002 = R（不迁移，用户重登）**，B3/B4 的「选定前不得开始」限制已解除。以下第 4 节为 M/H 方案的执行规范，**已废止，B4 不得实施**。

---

## 4. 迁移执行规范（**已废止**）

> **已废止：D-002 已于 2026-12-13 确认选择 R（不迁移，用户重登）。本节仅作历史与回退参考，WP-11B4 不得实施。**
>
> 若未来政策变更为 M/H，需重新走 ADR 评审，不得直接启用本节。
>
> 本节保留的理由：删除会丢失「若要迁移该怎么做」的分析成果；标注废止的成本更低、可追溯性更好。

### 4.1 状态机与状态文件

> **单点定义**：迁移/降级状态文件固定命名为 `plugin_isolation_state.json`（本节是两份交付物的唯一定义来源；ADR 仅在 §2.6 目录树中引用本节）。不得使用 `plugin_runtime_migration.json` 等别名；B4 的 DoD、ISO-M2/M5/M6 均按此路径断言。

`plugin_isolation_state.json`（v1 冻结草案）：

```json
{
  "schemaVersion": 1,
  "strategy": "migrate",
  "phase": "committed",
  "backupFileName": "cookies.legacy-backup-20261212T031500Z.json",
  "legacyCookieCount": 128,
  "migratedCookieCount": 96,
  "skippedCookieCount": 30,
  "duplicateCookieCount": 2,
  "expiredCookieCount": 0,
  "jarCount": 3,
  "requiresReLogin": [],
  "lastError": null,
  "startedAt": "2026-12-12T03:15:00Z",
  "updatedAt": "2026-12-12T03:15:02Z"
}
```

`phase` 取值与允许迁移：

```text
notStarted → backupCreated → preflightPassed → jarsWritten → verified → committed
     │             │                │              │            │
     └─────────────┴────────────────┴──────────────┴────────────┴──→ failed（可重试）
```

- 只有 `committed` 才允许删除/改写任何旧数据（本设计建议永不删除旧文件）。
- 任何阶段失败都写入 `failed` 与 `lastError`（可诊断、无敏感值），并保留下一步可重试的 checkpoint。
- `strategy = "reLogin"` 时 `phase = committed`，只维护 `requiresReLogin` 集合。

### 4.2 阶段 0：备份（在任何写入之前）

1. 若 `cookies.json` 存在：复制为 `cookies.legacy-backup-<UTC ISO8601 紧凑格式>.json`，逐字节校验大小与 SHA-256（Swift 可用 CryptoKit 或简单长度+完整读回比较；不新增依赖）。
2. 同一机制备份 `comic_source/<key>.data`（可选整体目录快照，或至少备份将被 overlay/改写的文件）；若产品选择不备份 `.data`，必须在文档中说明理由（本设计建议备份，成本低）。
3. 备份文件名写入状态文件；备份失败 → 迁移不开始（`failed`，`lastError = backupFailed`），旧数据完好。
4. 备份是**只读历史**，不得被运行时读取；保留策略：至少保留到用户手动清除或后续两个大版本（由产品定，P-3）。

### 4.3 阶段 1：严格预检

| 检查 | 通过条件 | 失败处理 |
|---|---|---|
| 状态文件 schema | 不存在或 `schemaVersion == 1` | 更高版本 → 不迁移、不写、按“未迁移”只读运行，提示升级 App |
| 旧文件存在性 | 不存在 → 视为全新安装，直接 `committed`，不再建 jar | — |
| 旧文件可读 | 读取成功 | 失败 → `failed`，保留文件，提示“旧登录数据不可读，可选择重新登录” |
| 旧文件 JSON 解码 | 严格 `[StoredCookie]` 解码成功 | 失败 → `corrupt`，**绝不**当作空；提供“忽略旧数据并继续（R 行为）”的显式用户选择 |
| 旧文件为空数组 | `legacyCookieCount == 0` → `committed` | — |
| 可用磁盘 | 预计写入大小 × 2 的空间 | 不足 → `failed`，不动旧数据 |
| 描述符可用 | `loadAll` 已成功返回源列表 | 未完成 → 延迟迁移到下次启动，不阻塞 App 启动 |
| jar 目录可写 | 可创建 `plugin_cookies/` | 失败 → `failed`，提示重试 |

预检必须**不产生任何写入**（除状态文件本身），失败时旧文件与 jar 均保持原样。

### 4.4 阶段 2：归属（见 3.1）

输出内存中的 `[sourceKey: [StoredCookie]]` 与三类跳过清单（`ambiguous`/`orphan`/`publicSuffix`，只记域与计数，不记值）。归属是纯函数，B4 必须有独立单测（Linux 可跑，不依赖 JSC）。

### 4.5 阶段 3：写入 jar

1. 对每个目标源：读取已有 jar（若有）→ 合并去重（`(name, domain, path)`，已存在者优先）→ 原子写。
2. 每写完一个源，在内存/状态中记录 `jarDone: [sourceKey]`（状态文件可增量更新，便于崩溃恢复）；单个源失败不阻塞其它源，但最终必须进入 `failed` 并可重试。
3. 所有写入不触碰 `HTTPCookieStorage.shared`。
4. 不写日志输出 Cookie 值；诊断只输出源 key、数量、域。

### 4.6 阶段 4：完整性校验

1. 逐 jar 重新解码，条目数 = 期望集合；抽样（或全量）断言 `domain` 属于该源允许域。
2. 断言没有把 `ambiguous`/`orphan` 的 Cookie 写入任何 jar（用域集合比较）。
3. 校验失败 → `failed`；不得删除旧文件或已写 jar（用户可手动重试；重试走幂等合并）。

### 4.7 阶段 5：原子提交

- 写 `phase = committed`、计数、`jarCount`、`updatedAt`，`.atomic` 替换状态文件。
- 提交后才允许 App 读取新 jar 作为唯一 Cookie 来源（`CookieStore` 默认路径已切换为 per-source，旧文件不再被任何代码读取）。
- 旧 `cookies.json` 保留原字节；不 rename、不删除（rename 会破坏“降级即恢复”的回滚路径）。

### 4.8 阶段 6：中断恢复与重跑

| 崩溃点 | 恢复行为 |
|---|---|
| 备份后、写 jar 前 | 状态 `backupCreated` → 重新预检（旧文件未变）→ 继续 |
| 写 jar 中 | `jarsWritten` 不完整；重跑按 `(name, domain, path)` 幂等合并，不会重复 |
| 校验中 | 重跑校验；失败可重试或回退到 R（用户选择） |
| 提交状态文件时 | `.atomic` 保证要么旧状态要么新状态；重跑从 `verified` 继续提交 |
| 旧文件被系统清理（tvOS Caches） | 视为全新安装：`committed`，无 jar，不崩溃；UI 不显示“迁移失败”（无法区分，按首次运行处理） |

### 4.9 并发与生命周期

- 迁移在 App 启动后、`loadAll` 完成后、任何源 runtime 被创建**之前**执行；执行期间 UI 可显示“正在准备插件数据”，但不阻塞首屏。
- 迁移由单任务执行（actor 或串行队列），防止两次启动/多次进入触发并发写。
- 若用户此时删除源：迁移快照中的描述符可能过期 → 归属时以当前 `sources` 为准；已删除源的 jar 不创建；删除操作优先于迁移（互斥锁按“删除 > 迁移”排序）。
- 迁移不创建任何 runtime、不求值任何插件 JS，避免执行不可信代码。

### 4.10 保留与清理

| 文件 | 迁移后 | 清理时机 |
|---|---|---|
| `cookies.json` | 只读保留 | 用户明确“清除旧登录数据”或产品规定的大版本清理 |
| `cookies.legacy-backup-*.json` | 只读保留 | 同上 |
| `plugin_cookies/<key>.json` | 唯一运行时来源 | 删除源时删该 jar（WP-11B3 ISO-C8） |
| `plugin_isolation_state.json` | 运行时状态 | 不清理；`schemaVersion` 升级时迁移 |

---

## 5. R 方案的执行规范

1. 首次启动（`plugin_isolation_state.json` 不存在）：扫描 `<key>.data`，计算 `requiresReLogin`（规则见 3.2），写状态文件（`strategy = "reLogin"`、`phase = "committed"`）。
2. 不改写 `.data`、不读取旧 Cookie、不创建 jar。
3. `FileSourceDataPersistence` 的 `isLoggedIn`/`authState` 增加 overlay（B4 scope 内）：
   - `requiresReLogin` 命中 → `.loggedOut`/`false`；
   - 成功登录 → B4 提供 `markIsolationReLoginSatisfied(sourceKey:)`（M-ICR-2），由登录成功路径调用；挂点在 `ComicSourceParser.login(sourceKey:account:password:)`（基线 `ComicSourceParser.swift:258`）/`reLogin(sourceKey:)`（基线 `:340`）成功分支、`importWebviewSession`（基线 `:298-338`）的 WebView/LAN 导入成功路径、`validateCookies(sourceKey:values:)`（基线 `:279`）的 Cookie 校验成功分支（成功时调用 `persistence.markSessionLoggedIn(.loggedInWithCookies)`，基线 `:287`；这是 Cookie 登录 / LAN Cookie 导入的唯一登录成功入口，漏挂则 Cookie 登录成功后 `requiresReLogin` 不会被清除，源会一直显示“需重新登录”）、以及 `withLoginExpiredRetry` 的自动 reLogin（基线 `:1130`）。Parser 内变更属 B2/B4 可批准范围，ViewModel 无需改（见 M-ICR-2）。
4. UI（ICR-5 / WP-11B5）：
   - 源管理页对应源显示“需重新登录”徽标；
   - 首次启动显示一次性说明（可关闭）；
   - “清空旧 Cookie 数据”按钮（可选，删除 `cookies.json` 与备份需二次确认）。
5. 日志只记录源 key 与数量，不记录 Cookie。

**验收关键**：不得出现“UI 显示已登录但请求匿名”的状态（3.2 第 3/4 条）；不得静默清除 `_localStorage` 或 account。

---

## 6. 集成变更请求（迁移相关）

| ID | 接口 / 改动 | 调用方 | 影响文件 | 回滚 |
|---|---|---|---|---|
| M-ICR-1 | `FileSourceDataPersistence` 增加只读迁移覆盖层：`isLoggedIn`/`authState` 查询 `PluginIsolationState.requiresReLogin`（状态文件路径可注入，便于测试） | 现有 `ComicSourceManager.isLoggedIn/authState` | `FileSourceDataPersistence.swift`（B4 scope 内）、`PluginIsolationState.swift`（B4 新建，或并入 CookieStore 迁移逻辑文件） | 删除覆盖层；状态文件保留但不再读取 |
| M-ICR-2 | 登录成功回调：成功后调用 `persistence.markIsolationReLoginSatisfied(sourceKey:)` | `ComicSourceParser.login(sourceKey:account:password:)`（基线 `ComicSourceParser.swift:258`）与 `reLogin(sourceKey:)`（基线 `:340`）成功分支、`importWebviewSession`（基线 `:298-338`）的 WebView/LAN 导入成功路径、`validateCookies(sourceKey:values:)`（基线 `:279`）的 Cookie 校验成功分支（成功时调用 `markSessionLoggedIn(.loggedInWithCookies)`，基线 `:287`；这是 Cookie 登录 / LAN Cookie 导入的唯一登录成功入口；调用方中，直接调用 Parser 的是 `BookshelfViewModel.validateAndLoginWithCookies()`（基线 `BookshelfViewModel.swift:163`，调用 Parser 的位置 `:181`）、`SettingsViewModel.validateCookies`（基线 `SettingsViewModel.swift:455`，转发 `sourceManager.parser.validateCookies` 在 `:458`）与 `LANCompanionServer`（基线 `LANCompanionServer.swift:261`），`SourceManagementView`（基线 `SourceManagementView.swift:518`）经 `SettingsViewModel.validateCookies` 间接调用 Parser；漏挂则 Cookie 登录成功后 `requiresReLogin` 不会被清除，源会一直显示“需重新登录”）、`withLoginExpiredRetry` 自动 reLogin（基线 `:1130`）。基线 `ComicSourceManager` **没有** `login/reLogin` 方法；`BookshelfViewModel.loginWithPassword`（基线 `:137`）/`reLoginSelectedSource`（基线 `:197`）与 `SettingsViewModel.loginWithPassword`（基线 `:441`）只调用 Parser，ViewModel 无需修改 | `ComicSourceParser.swift`（Parser 内变更属 B2/B4 可批准范围，需批准）；不改 ViewModel | 移除调用；用户可手动清除标记 |
| M-ICR-3 | 迁移完成后切换 CookieStore 默认读取路径（per-source jar）；`AppViewModel` 注入 `PluginCookieJarStore` | `AppViewModel`（`AppViewModel.swift:106-110`） | `AppViewModel.swift`（**不在 B3/B4 scope**，需批准） | 恢复注入全局 `CookieStore` |
| M-ICR-4 | 迁移 UI：状态/失败重试/“忽略旧数据”/“清除旧登录数据”；“撤销授权”（只停共享、不删 Cookie）与“清空该源 Cookie”（显式删数据）是两个独立动作 | 用户 | `SourceManagementView.swift`、`SettingsViewModel.swift`（ICR-5 / WP-11B5） | 移除 UI |
| M-ICR-5 | 迁移测试需要向 `CookieStore` 注入 `storageURL`（已支持）与向 persistence 注入目录（已支持）；无需新接口 | — | 仅测试 | — |

> M-ICR-2/3 是发布必需项：没有它们，R 方案会显示错误登录态或继续读旧 jar。若技术负责人不批准，B4 必须报告“迁移方案无法完整落地”，不得降级为静默行为。

---

## 7. 错误矩阵（迁移 / 降级）

> **D-002 = R 之后：标为「迁移」的行已废止，仅「降级」行有效。** 保留迁移行以便未来政策变更时参考。

| 场景 | 检测 | 状态 | 用户可见 | 数据后果 | 恢复 |
|---|---|---|---|---|---|
| 旧文件不存在 | `fileExists == false` | `committed`（fresh） | 无 | 无 | — |
| 旧文件空数组 | 解码成功且空 | `committed` | 无 | 无 | — |
| 旧文件损坏 | 严格解码失败 | `failed` | “旧登录数据损坏，可选择重新登录” | 旧文件原样 | 选 R；或修复文件后重试 |
| 旧文件不可读（权限） | 读取抛错 | `failed` | “无法读取旧登录数据” | 原样 | 重试/重启 |
| 状态文件 schema 更高 | `schemaVersion > 1` | `blockedByNewerSchema` | “请升级应用以处理登录数据” | 只读，不写 | 升级 App |
| 备份失败 | 写备份失败 | `failed` | “无法备份，迁移未开始” | 原样 | 释放空间重试；或选 R |
| 归属冲突（多源同域） | 候选 ≥ 2 | `skipped: ambiguous` | 迁移报告中计数（不列值） | 不写入任何 jar | 用户对这些源重登 |
| 无归属（孤儿域） | 候选 0 | `skipped: orphan` | 同上 | 旧文件保留 | 忽略 |
| 公共后缀 Cookie | validator 命中 | `skipped: publicSuffix` | 无 | 忽略 | — |
| 单源 jar 写失败 | 写抛错 | `failed`，其它源继续 | “部分登录数据未迁移” | 该源无 jar | 重试（幂等） |
| 校验失败 | 计数/域不符 | `failed` | 同上 | 已写 jar 可留可删 | 重试或回退 R |
| 磁盘满 | 预检/写失败 | `failed` | “存储空间不足” | 原样 | 释放空间 |
| tvOS 系统清理 Caches | 文件缺失 | 视为 fresh | 无 | 旧数据丢失（系统行为） | 用户重登；文档必须声明 |
| 迁移中断（kill） | 启动时 phase 非终态 | 继续恢复 | 静默重试，不弹错 | 幂等 | 自动 |
| R 方案首次启动扫描 `.data` 失败 | 解码失败 | `failed` 或保守标记 | “部分源的登录状态未知” | 不改数据 | 标记为需重登 |

---

## 8. 回滚矩阵

### 8.1 代码回滚

| 回滚点 | 操作 | 数据影响 | 用户影响 |
|---|---|---|---|
| B1 后 | revert B1 merge | 无（未接调用） | 无 |
| B2 后 | revert B2 | 无持久化变化 | 回到单引擎行为 |
| B3 后 | revert B3 | 新 jar 文件残留但旧代码忽略；旧 `cookies.json` 未动 | 回到全局 Cookie；B3 期间新登录写入的 jar 不被读取 → 升级期间登录丢失 |
| B4 后 | revert B4 | 旧文件/备份保留；状态文件残留但旧代码忽略 | 迁移过的 Cookie 不会被旧代码读取（旧文件内容仍是升级前快照）→ 需重登 |

### 8.2 数据回滚（不降级 App，只回到旧数据）

> **D-002 = R 之后：本节中「迁移产生的 jar 需回滚」的条目已废止**（未发生迁移，无 jar 需回滚）。「旧数据只读保留」条目仍然有效——`DECISIONS.md` 约束第 2 条要求旧数据结构**不得删除**，回滚到旧版本时仍可读。

- M/H：删除 `plugin_cookies/<key>.json` 与 `plugin_isolation_state.json`，旧 `cookies.json` 原样 → 下一次启动视为 fresh，进入 R 行为（若产品允许）或重新迁移。
- R：删除 `plugin_isolation_state.json` → 下次启动重新计算 `requiresReLogin`（若 `.data` 未改，结果相同）；删除标记不会恢复旧 Cookie（旧 Cookie 本来就没被使用）。

### 8.3 降级（安装旧版本 App）

| 升级前 | 升级后（M） | 降级回旧版本 | 结论 |
|---|---|---|---|
| 全局 `cookies.json` 有 A、B 两源 Cookie | 复制进 A/B jar；旧文件保留 | 旧版本只读 `cookies.json` | **升级前登录态完整恢复**（因为旧文件从未改写） |
| 升级后用户在 A 重新登录 | A jar 更新；旧文件仍旧值 | 旧版本读到旧值 | 升级后的新登录在降级后丢失，需重登 |
| R 方案 | 旧文件未被使用 | 旧版本读旧文件 | 升级期间的新登录（新 jar）丢失 |

- 因此**不双写**旧文件是本设计的硬约束：双写会让旧全局文件持续持有全部源 Cookie（隔离收益被抵消），并让“旧文件是升级前快照”的回滚语义失效。代价（降级后丢失升级期间登录）必须由产品接受（P-3）。
- 若产品要求“无损降级”，唯一替代是双写，需单独立项并重新评估安全收益。

---

## 9. 用户可见行为与发布文案（P-2/P-3）

必须由产品确认：

1. R 方案的一次性说明文案与位置（首启弹窗 or 设置页横幅）。
2. 源列表“需重新登录”徽标的样式与排序影响（是否置顶提醒）。
3. “清除旧登录数据”（删除 `cookies.json` + 备份）入口是否提供，及二次确认文案。
4. M/H 方案：迁移结果提示（成功/部分跳过/失败），是否允许“稍后处理”。
5. 隐私说明：登录 Cookie 现在按源隔离存储；用户可在源详情查看“涉及主机”与已授权域，并可撤销（D-001 要求）。
6. 升级说明中必须写明：同步 JS 死循环无法中断、单源自我破坏不防护等边界（ADR 2.1），不得使用“沙箱”“完全隔离”措辞。

---

## 10. 验证与证据（WP-11B4）

### 10.1 自动化测试（先写测试再实现）

| 测试文件 | 用例 | 所在平台 |
|---|---|---|
| `Tests/VeneraCoreTests/PluginIsolationMigrationWP11B4Tests.swift` | ADR 3.6 的 ISO-M1～M9：fresh、备份字节一致、幂等、损坏保留、崩溃恢复、schema 更高、R 标记范围、密码重登、按源删除 | 纯 Foundation + 临时目录：Linux 可跑（若测试文件 import JavaScriptCore 则整体 XCTSkip，见 10.3） |
| `Tests/VeneraCoreTests/PluginDataIsolationWP11B3Tests.swift` | ADR 3.1 ISO-D1～D7 | 需要 JSC → macOS |
| `Tests/VeneraCoreTests/PluginCookieIsolationWP11B3Tests.swift` | ADR 3.2 ISO-C1～C11（含白名单外拒绝 C4 与白名单内放行 C5/C6/C7） | 需要 JSC → macOS |
| `Tests/VeneraCoreTests/PluginIsolationPerformanceWP11B4Tests.swift` | ADR 3.5 ISO-P1～P4 | Apple-only 指标 → macOS/tvOS 真机 |

执行命令（macOS + Xcode 16+）：

```bash
swift test --filter PluginIsolationMigrationWP11B4Tests
swift test --filter PluginDataIsolationWP11B3Tests
swift test --filter PluginCookieIsolationWP11B3Tests
swift test --filter PluginIsolationPerformanceWP11B4Tests
# 回归
swift test --filter JSBridgeContractTests
swift test --filter ComicSourceParserAndManagerTests
swift test --filter CookieStoreScopeTests
```

**本机环境事实**：Linux，`which swift`、`which xcodebuild`、`which xcodegen` 均为空；以上命令一律 **NOT_RUN**，不得在报告或发布说明中写成“已通过”。

### 10.2 手工验收（Apple TV 真机）

1. 升级安装（覆盖旧版本）→ R 首启提示出现一次；Cookie/WebView 源显示需重登；密码源自动重登成功。
2. M/H：迁移后逐源验证登录态（用假源/测试服务器，不访问真实站点）。
3. 源管理页查看涉及主机、撤销授权、清空该源 Cookie；撤销后下一次请求立即不共享，且 **jar 内容不变（撤销不删 Cookie）**；只有显式“清空该源 Cookie”才删除登录数据（ADR ISO-C7，P2-5 冻结语义）。
4. 删除源：仅该源 jar 与 `.data` 被删除；其它源登录态不变。
5. 降级安装旧版本：升级前的旧 `cookies.json` 登录态恢复；升级期间新登录丢失（预期行为）。
6. tvOS 清理 `Library/Caches` 后重启：不崩溃，按 fresh 处理。

### 10.3 Linux/CI 门禁策略

- 纯策略测试（归属算法、状态机、备份/校验/幂等、R overlay）不得 import JavaScriptCore，必须在 Linux 可编译运行。
- 任何依赖 JSC 的测试文件沿用 WP-07A 的 `#if canImport(JavaScriptCore)` 门禁，Linux 上 `XCTSkip` 并在报告中标注“待 macOS 验证”，不得标记 PASS。

---

## 11. 发布限制（B4 必须写入 `WP-11B4-VERIFICATION.md`）

1. 同步 JS 死循环不可中断；单源卡死只能重启 App。
2. 每源内存/冷启动数值需真机核实，未核实前不得对外承诺具体毫秒/MB。
3. Cookie 存储为明文 JSON（既有事实）；隔离不改变这一点，建议后续单独立项迁移 Keychain。
4. tvOS 存储位于 `Library/Caches`，系统可清理登录数据与状态文件。
5. R 方案下 Cookie/WebView 源需重登；M/H 方案下存在归属跳过项。
6. 不双写旧 Cookie 文件 → 降级会丢失升级期间的登录。
7. 授权后的跨域/跨源共享是产品功能，不视为漏洞；未授权访问必须拒绝且可诊断。
8. 迁移未完成（`failed`）时不得阻断 App 启动，但必须在 UI 明示“登录数据未迁移”。

---

## 12. 未决项与批准检查表

| 编号 | 内容 | 负责人 | 阻塞 |
|---|---|---|---|
| ~~D-002~~ | ~~选择 M / R / H~~ **→ 已确认 = R（不迁移，用户重登），2026-12-13** | 产品负责人 | **已关闭**，不再阻塞 WP-11B3 |
| P-2 | R 的提示文案与标记展示；overlay vs `.data` 标记 | 产品负责人 | B4 UI |
| P-3 | 旧文件/备份保留期限；是否接受降级丢失升级期间登录 | 产品负责人 | B4 清理策略、回滚承诺 |
| P-4 | 是否提供“清除旧登录数据”入口 | 产品负责人 | B4/UI |
| T-7 | 归属算法细节（可注册域近似、多源同域判定）与 sanitize 规则 | 技术负责人 | B4 实现 |
| T-8 | M-ICR-2/3 的 scope 批准（登录成功回调挂点在 `ComicSourceParser`，ViewModel 不改；AppViewModel 注入） | 技术负责人/集成负责人 | R/M 完整落地 |
| T-9 | 状态文件 `schemaVersion` 兼容策略 | 技术负责人 | B4 |

批准顺序建议：先确认 D-002，再批准 ADR 的 T-1～T-6 与本文 T-7～T-9，最后填实 WP-11B4 scope。任何一项未批准时，B4 只能交付设计/测试骨架，报告中必须标注 BLOCKED 而非 DONE。

---

## 13. 附录：术语与示例

### 13.1 术语

| 术语 | 含义 |
|---|---|
| jar | 一个 `CookieStore` 实例及其 JSON 文件（`plugin_cookies/<key>.json`） |
| realm | 一组允许共享 Cookie 的源 + 主机集合（`plugin_cookie_realms.json`） |
| host-only | RFC 6265 中无 Domain 属性的 Cookie，仅对设置它的主机生效 |
| 高置信归属 | 描述符主域与 Cookie 域精确匹配且仅一个候选源 |
| overlay | R 方案下由状态文件覆盖 `.data` 登录态，而不改写 `.data` |
| 降级 | 用户安装回旧版本 App |

### 13.2 R 状态示例

```json
{
  "schemaVersion": 1,
  "strategy": "reLogin",
  "phase": "committed",
  "requiresReLogin": ["komiic", "manhuagui"],
  "legacyCookieCount": 128,
  "updatedAt": "2026-12-12T03:15:00Z"
}
```

### 13.3 M 迁移 skipped 报告示例（无 Cookie 值）

```json
{
  "ambiguous": [
    { "domain": "example.com", "candidates": ["alpha", "beta"] }
  ],
  "orphan": ["old.example.net"],
  "publicSuffix": [],
  "counts": { "migrated": 96, "skipped": 30, "duplicate": 2, "expired": 0 }
}
```

### 13.4 相关代码位置（基线 `62bc357`）

- `Sources/VeneraCore/Sources/FileSourceDataPersistence.swift:18-22`（数据文件路径与 sanitize）
- `Sources/VeneraCore/Sources/FileSourceDataPersistence.swift:133-179`（isLoggedIn/authState/凭据）
- `Sources/VeneraCore/Services/CookieStore.swift:22-36`（默认路径与注入）
- `Sources/VeneraCore/Services/CookieStore.swift:240-269`（静默解码与持久化格式）
- `Sources/VeneraCore/Models/AccountModels.swift:120-133`（`hostOnly` 兼容解码）
- `Sources/VeneraCore/ViewModels/AppViewModel.swift:106-110`（单 CookieStore 装配）
- `Sources/VeneraCore/Sources/ComicSourceManager.swift:69-71, 360-364`（`comic_source` 目录与元数据文件）
- `Sources/VeneraCore/Models/VeneraStoragePaths.swift:9-20`（tvOS 存储根）
