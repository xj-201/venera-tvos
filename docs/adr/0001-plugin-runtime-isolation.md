# ADR 0001：插件运行时隔离与受控跨域授权

- 状态：Proposed（待技术负责人批准；**D-002 已于 2026-12-13 确认为 R**，不再阻塞 WP-11B1/B3/B4）
- 日期：2026-12-12
- 基线：`62bc3573ab7cfec8ddaeb82867c5c5adc9b7a8d3`（集成分支 `integration/venera-tvos-multiagent`）
- **发布列车**：**本轮发布不含 WP-11B（D-C2）。本 ADR 获批不等于进入本轮发布列车。**
- 决策者：产品负责人（信任模型承诺、D-002 旧数据策略、用户可见行为）、技术负责人（接口、预算、分阶段与回滚）
- 前置输入：
  - `docs/agent-handoff/DECISIONS.md` D-001（已拍板：半可信 + 可信来源白名单）
  - `docs/agent-handoff/DECISIONS.md` D-002（**已确认 2026-12-13**：不迁移，让用户重登）
  - `docs/MODIFICATION_PLAN.md` 第 0 节、WP-11A、WP-11B
  - `docs/agent-handoff/WP-11B1`～`WP-11B3` 任务卡（WP-11B4 已随 D-002 废止删除）
  - WP-02 / WP-07A / WP-08A / WP-08B / WP-08C 已交付报告（复用既有接口与取消模型）
- 本文只做设计，不包含任何生产代码。所有接口签名是待实现的冻结草案，标识为“冻结草案”的接口一经 WP-11B1 的 `WP-11B1-INTERFACE.md` 采纳，后续卡片不得单方面改名。
- 引用口径：以符号名（`类型.方法` 或文件内符号）为主引用；`文件:行号` 一律是**基线提交 `62bc3573ab7cfec8ddaeb82867c5c5adc9b7a8d3` 的位置附注**，仅供定位，跨提交会漂移，不得当作接口约定。
- 关联交付：原 `docs/PLUGIN_ISOLATION_MIGRATION.md`（D-002 方案对比、迁移与回滚细则）因 D-002 选择“不迁移、用户重登”已废止删除；决策记录见 `docs/agent-handoff/DECISIONS.md`

---

## 0. 结论速览

| 编号 | 决策 | 状态 |
|---|---|---|
| K1 | 插件按“半可信”处理，安全承诺按 D-001 边界执行 | 已由 D-001 约束 |
| K2 | 每源独立 `JSVirtualMachine + JSContext + serial queue`，复用现有 `JSEngine`（它已自建 VM） | 本 ADR 决定，待技术负责人批准 |
| K3 | `ComicSourceParser` 保留全部现有外观方法，内部按 `sourceKey` 向 runtime registry 取租约 | 本 ADR 决定，待批准 |
| K4 | Runtime Registry 负责创建/租约/容量/淘汰/失效销毁；不新增第二套取消体系 | 本 ADR 决定，待批准 |
| K5 | Bridge 的 sourceKey 来自原生 runtime 身份；JS 消息里的 `key` 只用于一致性校验，不再作为授权凭据 | 本 ADR 决定，待批准 |
| K6 | Cookie 默认每源独立 jar；RFC 域 Cookie 保持原语义；跨主机/跨源共享必须由用户显式授权，插件不得自我声明 | D-001 约束 + 本 ADR 细化 |
| K7 | 旧数据：`${key}.data` 已按源隔离，不需要迁移；仅 Cookie 需要决策（迁移 vs 重登） | **D-002 已确认 = R（不迁移，用户重登）**；本文 §2.7 与迁移文档第 4 节保留为历史与回退参考 |
| K8 | 运行时预算：默认最大 4 个活跃 runtime（其中后台批处理最多 2 个）、每 runtime 稳态 24 MiB 目标/32 MiB 告警、进程总预算告警上限 4 × 32 = 128 MiB（稳态目标 96 MiB）、空闲 300 s 淘汰；聚合搜索并发上限 = 运行时上限；所有数值需真机/Instruments 核实 | 建议值，待产品/技术批准并在真机核实 |
| K9 | 取消只复用 WP-07A 的 `JSOperation`/`JSOperationRegistry`/generation；runtime 层只增加 `instanceID` 身份校验 | 已由 WP-07A 冻结约定约束 |
| K10 | B1→B2→B3→B4 严格串行；B1/B2/B3 合入集成分支但不作为可发布版本，B4 才是发布门槛 | 本 ADR 决定，待批准 |

---

## 1. 背景：现状为什么需要隔离

基线实现是“单 `JSEngine` + 单 `JSContext` + 单 serial queue”承载全部插件。已核实的共享面：

| 共享对象 | 位置（基线） | 后果 |
|---|---|---|
| 唯一 `JSContext` 与全局对象 | `JSRuntimeCore`（`JSEngine.swift:274-314`）、`JSEngine.initializeContextOnQueue`（`:708-745`） | 所有源共享 `Network`、`ComicSource.sources`、`Image`、`Timer`、`sendMessage` |
| `ComicSource.sources` | `ComicSource.sources` 声明（`Resources/init.js:1227`）；`ComicSourceParser.parse` 注册（`ComicSourceParser.swift:127-128`） | 任一源可读取/覆盖其它源注册的实例与 settings |
| 原生网络 Hook | `ComicSourceParser.parse` 安装点与 `networkSourceHookJS`（`ComicSourceParser.swift:131-134, 201-254`） | 每个源 `parse` 时都会尝试包装全局 `Network.sendRequest`；`__veneraNetworkProxyHookInstalled` 使“先装者”截获之后所有源的请求（当前已是一个真实的跨源拦截面） |
| `SendMessageBridge` 的 key 信任 | `SendMessageBridge.handleLoadData`/`handleSaveData`/`handleDeleteData`/`handleLoadSetting`/`handleIsLogged`（`SendMessageBridge.swift:244-315`） | `key` 完全来自 JS 消息；任一源可读写任意源的数据、设置、账号 |
| Cookie 单 jar | `CookieStore` 读写实现（`CookieStore.swift:40-153`）；`AppViewModel.init` 注入（`AppViewModel.swift:106-110`） | 任一源可读取/写入/删除所有域的 Cookie |
| 图片 Hook 表 | `JSRuntimeCore.imageHooks` 声明（`JSEngine.swift:298`）、`invokeImageOnResponse`/`invokeImageOnLoadFailed` 与释放（`:489-600`） | Hook token 全局有效，不绑定来源 |
| 持久化文件 | `FileSourceDataPersistence.dataFileURL`（`FileSourceDataPersistence.swift:18-22`） | 文件按 key 分片，但调用方传入的 key 来自 JS |
| 唯一运行时队列 | `JSRuntimeCore.queue`（`JSEngine.swift:305`） | 一个源的同步死循环或大量排队操作阻塞全部源与依赖 JS 的 UI 功能 |
| reload 只清 JS 注册 | `ComicSourceManager.reload`（`ComicSourceManager.swift:134-139`） | 旧 context 不销毁；虽然 WP-07A 的 generation 会拦旧 Promise，但仅在 `JSEngine.reset()` 触发时生效，Manager 的 reload 路径不触发 |

WP-02 已修正 Cookie 作用域规则（`CookieStore.ScopeTests`），WP-07A 已冻结取消/代际模型，WP-08A/08B/08C 已限制响应字节、图片像素与缓存生命周期。本 ADR 在此基础上解决“源与源之间”的隔离，不改插件公开 JS 协议。

---

## 2. WP-11A 十问逐条回答

### 2.1 问题 1：插件信任模型与安全承诺边界

**结论（D-001 已拍板）：插件是“半可信”。**

| 对象 | 信任级 | 含义 |
|---|---|---|
| 宿主代码 | 可信 | 负责校验、授权、隔离与诊断 |
| 用户安装的插件 | 半可信 | 不得访问其它源的数据、设置、账号、Cookie；只能按用户意图使用自己的数据 |
| 用户显式授权的域/源 | 受控可信 | 仅在授权条目列出的域/源范围内共享 Cookie 与登录态 |
| 插件自报的 `key`/`name`/`version`/`url`/所谓“白名单” | 不可信输入 | 安装时校验格式与唯一性，但永不作为授权凭据 |

**能防什么（本 ADR 交付的防护面）**

| 威胁 | 机制 | 验证用例（见第 3 节） |
|---|---|---|
| A 读/写/删 B 的 `data`、`settings`、`account`、`_localStorage` | Bridge 用原生 `sourceKey`，跨源 key 直接拒绝并产生可诊断错误 | ISO-D1～D4 |
| A 读/写/删 B 域的 Cookie | 每源独立 jar；跨源与跨主机共享需显式 realm 授权 | ISO-C1～C3、C7 |
| A 覆盖 `ComicSource.sources` 或伪造源实例 | 每源独立 VM，`ComicSource.sources` 只包含自己；Manager 用原生 descriptor 路由 | ISO-D5 |
| A 包装/替换共享 `Network`、`Image`、`Timer` 全局函数 | 每源独立 VM + 独立 `init.js` 求值，无共享全局 | ISO-X4、ISO-L2 |
| A 通过 `__veneraSourceKey`、`X-Venera-Source-Key` 头或 `extra` 伪造身份 | Bridge 删除保留键并由原生写入；NetworkClient 以原生参数为准 | ISO-D6 |
| A 的旧 Promise 写入删除/重载后的新 runtime | runtime `instanceID` + WP-07A generation 双重校验 | ISO-L7 |
| 一个源的异步慢请求/零延迟 timer 阻塞其它源 | 每源独立 serial queue + 独立 VM（异步等待不占 JS 队列） | ISO-X1、X2、X3 |
| 删除/禁用源后继续通过租约执行 | Registry 先禁新租约，再 drain/cancel，最后销毁 context | ISO-L3～L6、L8、L9 |
| 删除一个源误删其它源数据 | 文件与 jar 按 key 分片 + 删除范围显式测试 | ISO-L8、ISO-C8、ISO-M9 |

**明确不能防什么（必须写进产品文案与设置页说明，不得对外宣称“沙箱”）**

1. **同步 JS 死循环 / 长时间同步计算**：JavaScriptCore 没有公开的线程中断或执行时间上限 API（`JSContextGroupSetExecutionTimeLimit` 属于私有头文件，App Store 应用不可用）。`while(true){}` 会永久占用该源自己的 serial queue 与该 runtime：该源所有操作排队、租约无法释放、只能重启 App 恢复；其它源不受影响。WP-07A 的 `withTimeout` 是协作式取消，不能中断已进入的同步执行。这是本设计的**首要不防护项**。
2. **单源自我破坏**：插件可以删除/覆盖自己的 `data`、`settings`、`account`、`_localStorage`，伪造自己的登录态，返回错误内容，清空自己的 Cookie。宿主不保护插件免于自身行为。
3. **用户显式授权的跨域共享**：一旦用户授权 `realm`，该源就可按授权读取/写入指定域的 Cookie；授权范围内的数据流动是产品意图，不再视为攻击。授权界面必须明确列出域与源，并可随时撤销。
4. **插件把合法读取的数据外发**：网络出口不设域名单（插件必须能抓任意站点），无法阻止插件把自己合规读取的数据发送到自己的服务器。
5. **资源消耗型攻击**：单响应大小受 WP-08A 预算、单图像素受 WP-08B 预算、磁盘缓存受 WP-08C 限制，但没有每源 CPU 配额、请求速率配额或总带宽配额；大量请求仍可拖慢设备。
6. **进程内逃逸与 JSC 漏洞**：隔离是同一进程内的逻辑隔离，不是 OS 沙箱；恶意脚本利用 JavaScriptCore 内存漏洞可越过全部 JS 层隔离。
7. **UI 欺骗**：`showMessage`、`showDialog`、`showInputDialog`、`launchUrl` 的内容由插件控制，可冒充其它源或系统提示。可在 UI 层加来源前缀（建议，见残余风险），但不能阻止社工。
8. **剪贴板侧信道**：`setClipboard`/`getClipboard` 是全局剪贴板，A 可以读到 B 或用户复制的内容。
9. **存在性/计时侧信道**：插件可推断设备上是否存在某源、某操作耗时等元信息。
10. **用户主动操作**：用户自己安装恶意插件、授权恶意域、删除数据，不在防护范围。

### 2.2 问题 2：是否采用每源独立 `JSVirtualMachine + JSContext + serial queue`

**结论：采用。每个源一个 runtime，runtime 内含独立 `JSVirtualMachine`、独立 `JSContext`、独立 serial `DispatchQueue`。**

关键事实：现有 `JSEngine` 每次初始化已经创建新的 `JSVirtualMachine`（`JSEngine.initializeContextOnQueue`，基线 `JSEngine.swift:708-710`），因此“每源一个 JSEngine 实例”天然就是“每源一个 VM + 一个 context + 一个队列”（`JSRuntimeCore.queue`，基线 `JSEngine.swift:305`）。本任务不需要改写 JS 执行内核，只需要增加身份、租约、容量与生命周期管理。

| 备选方案 | 判定 | 理由 |
|---|---|---|
| A. 保持单 VM/单 context（现状） | 否决 | 无法阻止跨源全局劫持与数据读取；一个死循环冻结所有源 |
| B. 单 VM / 多 context | 否决 | 全局对象虽隔离，但同一 `JSVirtualMachine` 共享 VM 锁与 GC 堆，一个 context 的同步长任务阻塞同 VM 全部源；一个源的内存压力拖垮全部 |
| C. 每源 VM + context + serial queue | **采用** | 全局隔离、队列隔离、GC 隔离；与现有 `JSEngine` 的线程模型一致，改动集中在注册表与路由层 |
| D. 每源独立进程 / XPC | 否决 | tvOS 上无法为每个插件承载独立 JSC 进程与同步桥接回调，扩展资源受限，工程代价不可接受 |
| E. 每源 WKWebView | 不可行 | tvOS 不提供 WebKit；现有 WebView 登录本身就是通过 LAN 二维码在手机侧完成 |
| F. 每源 VM 但共享队列 | 否决 | VM 隔离生效，但一个源的同步任务仍会阻塞所有源，失去队列隔离收益 |

代价与缓解：

- `init.js`（1525 行）每个 runtime 求值一次；WP-07A 的 `InitScriptCache` 已缓存文本，B1 建议支持跨 runtime 共享同一 `InitScriptCache` 文本缓存，避免 N 次读盘（仍每个 VM 求值一次，这是隔离的必要成本）。
- 内存随活跃 runtime 线性增长；由 K8 的容量上限与淘汰策略约束。
- 创建/销毁有可测量成本；由 K8 的预算与惰性淘汰平衡。

### 2.3 问题 3：`ComicSourceParser` 如何保留外观接口并按 sourceKey 路由

现状证据：`ComicSourceParser` 的全部业务方法第一个参数就是 `sourceKey`（业务方法区间见基线 `ComicSourceParser.swift:258-1100`，例如 `login(sourceKey:account:password:)`、`search(sourceKey:...)`、`loadComicInfo(sourceKey:comicId:)`、`getImageLoadingConfig(sourceKey:...)`）。ViewModel 通过 `sourceManager.parser.<method>(sourceKey: source.key, ...)` 调用（Bookshelf 13、ComicDetail 9、Comments 6、Discover 11、Reader 2、Settings 5，共 46 处/6 个文件），**没有任何 ViewModel 直接持有 `JSContext` 或 `JSEngine`**。

因此外观接口可以原样保留，只把类内部从“持有单 engine”改为“持有 registry + 按 key 取租约”：

```swift
// 冻结草案（WP-11B2 实现；方法名、参数顺序、返回类型与现状一致）
public final class ComicSourceParser: Sendable {
    private let registry: PluginRuntimeRegistry

    public init(registry: PluginRuntimeRegistry) {
        self.registry = registry
    }

    // 以 search 为例，其余方法同构
    public func search(sourceKey: String, keyword: String, page: Int, ...) async throws -> ComicPageResult {
        try await registry.withLease(sourceKey, purpose: .search) { engine, identity in
            let json = try await engine.evaluateJSON(js)
            // 旧 runtime 的结果不得进入新状态：先验身份，再做纯映射
            guard await registry.isCurrent(identity) else {
                throw PluginRuntimeError.runtimeInvalidated(sourceKey: identity.sourceKey,
                                                            instanceID: identity.instanceID)
            }
            return Self.parseSearchResult(json)
        }
    }
}
```

规则：

1. **所有公开方法签名不变**，ViewModel 零改动（验收标准“ViewModel 无需知道每源 context 存在”）。
2. `parse(script:filePath:existingKeys:runInit:)` 没有现成 key（key 由插件脚本运行时产生），采用“临时 runtime → 绑定 → 转正”两阶段：
   - `registry.beginProvisional(recipeTemplate:)` 创建一个未绑定身份的 runtime；
   - 在该 runtime 内执行脚本、读取并校验 `key`（`isValidSourceKey`、唯一性检查保持不变）；
   - `registry.commitProvisional(lease, sourceKey: descriptor.key)` 把原生身份绑定到该 runtime，之后才允许 `runInit`；
   - 任何失败路径调用 `registry.discardProvisional(lease)` 销毁，不留半初始化 VM。
   - 未绑定身份期间的数据类 Bridge 操作按 P2-7 冻结策略执行（**建议方案，待产品/技术负责人批准**，并列为 T-1 冻结项，B2 不得自行扩大或缩小）：
     - `load_data`/`save_data`/`delete_data`/`isLogged` 必须 fail-closed（`VENERA_RUNTIME_UNAVAILABLE`），不得用 JS 消息里的 `key` 猜测身份；
     - `load_setting` 例外：不读 `.data`、不落盘，只回退到该插件自身 descriptor 声明的设置默认值；取不到默认值时返回 `undefined`，不抛异常。选择该例外的理由：抛异常会把本来可导入的插件变成导入失败。**这是已知限制/兼容性风险，不是行为等价**：基线 `SendMessageBridge.handleLoadSetting`（基线 `SendMessageBridge.swift:286-315`）先读 `persistence.loadSetting`（`:291-294`），只要实例的 `key` 已在调用前赋值（`init.js:1141` 的 `key` 字段，`init.js:1167` 的 `loadSetting` 使用 `this.key`），基线在顶层/构造期就能读到已保存的设置值；隔离后的临时 runtime 无原生身份，只能返回默认值/`undefined`，属于可观察的行为变化。发布说明必须列为已知限制（见 §6.3 第 10 条），B2 不得自行放宽或静默；
     - 顶层调用 `load_data` 的插件仍会在导入阶段失败，列为已知限制（见 §6.3 第 9 条）；若后续发现真实插件依赖，另开任务评估“可推导的 provisional 只读身份（仅本源 `.data`、禁止跨源）”，不得由 B2 临场放宽。
3. `runInit(sourceKey:)`、`unregisterSource`、`clearAllSourcesInJS` 改为 registry 路由：runInit 用租约；unregister/clearAll 由 registry 的 `invalidate(key)`/`invalidateAll()` 取代（删除 JS 全局清空语义，见 2.4）。
4. 现有按源解析 `ComicSource.sources[key]` 的 JS 代码保持不变：每个 runtime 的 context 只有自己，`ComicSource.sources` 自然只含一个实例。
5. `parse` 中 `try? await self.runInit`（`ComicSourceParser.parse`，基线 `ComicSourceParser.swift:149`）必须改为向上抛出或由 Manager 收集进 `loadErrors`，不得继续吞错（本任务纪律：新增路径禁止 `try?` 吞错）。
6. `ComicSourceParser.networkSourceHookJS`（基线 `ComicSourceParser.swift:201-254`）的移除**冻结为推迟到 B3**，与 Bridge 原生 `__veneraSourceKey` 注入同批切换（**建议方案，待产品/技术负责人批准**）。理由：该 hook 是基线唯一的 `__veneraSourceKey` 注入通道（基线 `:238-250`），`NetworkClient` 依赖它按源选择代理会话（`NetworkClient.sendRequest` 的 `proxyStore.session(forSourceKey:)`，基线 `NetworkClient.swift:119-120`）；若 B2 先移除、B3 才原生注入，则 B2–B3 窗口内每源代理策略会静默失效（`sourceKey` 变 nil → 回退 global/direct 会话），这是无法用测试发现的功能退化。B2 保留该 hook（与基线一致，不新增跨源面）；B3 移除 hook 的同批必须补两类契约测试（ISO-X7）：移除后原始 `extra` 不含任何身份字段的调用由 Bridge 原生补 `__veneraSourceKey`；`NetworkClient` 按 sourceKey 选择代理会话的归属断言，`sourceKey` 为 nil 时回退 direct/global 只允许出现在无 runtime 身份的原生调用。该移除涉及 `ComicSourceParser`（`parse` 内安装点在基线 `:131`，常量在 `:201-254`），超出 WP-11B3 任务卡原 Write scope（任务卡 §6 禁改 Manager/Parser），因此以 **ICR-9** 申请 B3 写范围扩展（需集成负责人批准）；未获批准时 B3 不得删除 hook，必须在报告中列为本阶段未完成项，不得声称已移除。
7. `ComicSourceParser`/`ComicSourceManager` 的 `public let engine: JSEngine` 不再成立：一个 Manager 对应多个 engine。**这是对外 API 变更**，调用方仅 `ImageCacheService`（8 个调用行、逻辑 5 处，逐行见 ICR-1）与测试（5 处，`manager.engine` 调用行），见第 4 节集成变更请求 ICR-1/ICR-2。

### 2.4 问题 4：Runtime 的创建、并发、删除、重载、异常重置与 in-flight lease

**状态机（每个 sourceKey 一个槽位）**

```text
unregistered ──register(recipe)──> idle
idle ──lease──> creating ──prepare成功──> ready ──last release──> idle
creating ──prepare失败──> failed ──下一个 lease──> creating（可重试）
ready/idle ──invalidate──> draining ──drain超时或租约归零──> destroyed
destroyed ──lease（有 recipe）──> creating
```

**创建**

- `lease(sourceKey)` 时按 recipe 惰性创建；同一 key 的并发 lease 只创建一个 runtime（single-flight，沿用 WP-08C 的“service-owned Task”教训：创建任务由 registry 持有，不继承某个等待者的取消）。
- 创建步骤：`JSEngine(sourceKey:)` → `ensureInitialized()`（求值 `init.js`）→ 求值插件脚本并实例化 → 登记 `ComicSource.sources[sourceKey]` → 若 `runInit` 则执行 `init()`。整段在 runtime 自己的 serial queue 上执行。
- 创建失败：标记 `failed`，错误带 sourceKey 与原因返回给调用者；不缓存失败 Task，下一次 lease 重试（避免一次瞬时失败永久禁用源）。

**并发**

- 每个 runtime 串行执行 JS；跨 runtime 并行。
- 每 runtime 队列深度上限 `maxQueuedOperationsPerRuntime`（建议 8）；超过时不排队，抛 `PluginRuntimeError.queueDepthExceeded`，避免单源无限堆积内存。
- **租约生命周期（P2-4 冻结为唯一规则；建议方案，待产品/技术负责人批准）**：租约跟随 `withLease` 调用生命周期，从取得到调用返回（**含挂起的 Promise 与等待网络的整段时间**）一直持有；不存在“JS 队列空闲即视为可淘汰”的中间状态。挂起中的慢网络会占用槽位，靠 `maxLeaseWaitSeconds`（建议 30 s）等待 + 用户可见的“运行时繁忙”兜底；`idleEvictionSeconds` 只作用于租约归零（`activeLeaseCount == 0`）且无排队操作的 runtime。淘汰判定、drain 宽限、`activeLeaseCount` 指标与 ISO-L3/L4/L13 均按这一条解释。为避免淘汰永远等不到，销毁策略仍是“先 drain 宽限，再强制 cancel”（见下）。

**租约（lease）**

```swift
// 冻结草案
public struct PluginRuntimeLease: Sendable {
    public let identity: PluginRuntimeIdentity   // sourceKey + instanceID
    public let engine: JSEngine
    public func release() async                   // 幂等；重复 release 无副作用
}

public actor PluginRuntimeRegistry {
    public func lease(_ sourceKey: String, purpose: PluginOperationPurpose,
                      leaseClass: PluginRuntimeLeaseClass = .foreground) async throws -> PluginRuntimeLease
    public func withLease<T: Sendable>(
        _ sourceKey: String,
        purpose: PluginOperationPurpose,
        leaseClass: PluginRuntimeLeaseClass = .foreground,
        _ body: @Sendable (JSEngine, PluginRuntimeIdentity) async throws -> T
    ) async throws -> T
    public func isCurrent(_ identity: PluginRuntimeIdentity) async -> Bool
    public func invalidate(_ sourceKey: String) async
    public func invalidateAll() async
    public func unregister(_ sourceKey: String) async
    public func retainOnly(_ keys: Set<String>) async
    public func metrics() async -> PluginRuntimeMetrics
}
```

- `PluginRuntimeLeaseClass`（B1 冻结草案）：`.foreground`（默认，用户可见操作）与 `.backgroundBatch`（历史刷新、元数据补全）。`backgroundBatch` 合计活跃 runtime 不超过 `maxBackgroundRuntimes`；容量不足时前台等待者优先获得释放出的槽位，后台等待者让路且超时后放弃本次（只记 metrics，不抛用户可见错误）。
- `withLease` 用 `defer`/取消安全的释放路径，调用方 Task 取消不会泄漏租约；取消语义仍由 `JSEngine` 的 `JSOperation` 完成（见 2.9），registry 不实现第二套取消。
- 等待容量超过 `maxLeaseWaitSeconds`（建议 30 s）抛 `leaseTimedOut`；等待者可被取消，取消时从等待队列移除。

**删除 / 禁用 / 重载 / 异常重置**

- 删除（`deleteSource`）：`registry.unregister(key)` → 状态置 `draining`（禁止新 lease）→ 等待活跃租约归零最多 `drainGraceSeconds`（建议 2 s）→ `engine.shutdown()`（取消在途 operation、resume 取消、丢弃 context，不再重建）→ 槽位销毁；随后删除 `.js`、`.data`、jar（**D-002 = R 不改变这一点：jar 仍需删除**，见 ICR-10）。
- 禁用：与删除相同地销毁 runtime，但保留 recipe；重新启用后惰性重建。理由：禁用源不应占内存；设置与账号在 `.data` 中不受影响。
- 重载（文件内容变化/`reload()`）：`invalidateAll()` 后按新文件重建；旧 `instanceID` 全部失效，旧 Promise 结果被 `isCurrent` 拒绝。
- 异常重置：`JSEngine` 初始化失败、context 丢失、连续 JS 崩溃超过阈值（建议 3 次/10 分钟）→ 标记 `failed` 并销毁；下一次使用重建。**不得**复用半损坏的 context。
- `JSEngine` 新增终止语义（B1 冻结草案）：

```swift
extension JSEngine {
    /// 递增 generation、cancelAll、清 hooks/bridge、丢弃 context/vm，且不重新初始化。
    /// 之后所有 evaluate 入口抛 PluginRuntimeError.runtimeInvalidated，禁止“复活”。
    public func shutdown() async
    /// 只读诊断：当前 context 代际（供 registry/测试断言，不参与授权）
    public var currentGenerationForDiagnostics: JSGeneration { get }
}
```

> `shutdown()` 必须与 `reset()` 区分：`reset()` 会重建 context（现有实现），销毁 runtime 时不能重建，否则被销毁的源会以新 context “复活”并继续接受旧队列任务。

**`instanceID` 与 generation 的分工**

- `instanceID`（UUID）：runtime 实例身份，用于路由层拒绝“旧 runtime 的结果覆盖新 runtime”。
- `generation`（WP-07A `JSGeneration`）：同一 engine 内 context 代际，用于拒绝旧 Promise 回调在新 context 落地。
- 两者都要校验，不能互相替代：`instanceID` 防跨实例，`generation` 防同实例 resets。

### 2.5 问题 5：Bridge 如何在 Swift 侧绑定可信 sourceKey

**身份注入链**

```text
PluginRuntimeRegistry（原生，唯一真值）
  └─ 创建 JSEngine(sourceKey: "komiic", runtimeInstanceID: UUID)
       └─ JSRuntimeCore 持有 identity
            └─ SendMessageBridge(dependencies:..., nativeSourceKey: "komiic")
                 └─ 所有 handler 只用 nativeSourceKey；JS 消息 key 仅做一致性校验
```

**冻结草案**

```swift
public struct PluginRuntimeIdentity: Hashable, Sendable {
    public let sourceKey: String
    public let instanceID: UUID
}

public final class SendMessageBridge {           // internal
    init(dependencies: JSBridgeDependencies,
         queue: DispatchQueue,
         initScriptProvider: @escaping @Sendable () -> String?,
         nativeSourceKey: String?)                // nil = 未绑定的临时 runtime，数据类操作 fail-closed
}
```

**逐 handler 规则**

| JS 方法 | 现状（基线） | 隔离后规则 |
|---|---|---|
| `load_data` / `save_data` / `delete_data` | 用消息 `key` 直接访问 persistence（`SendMessageBridge.handleLoadData`/`handleSaveData`/`handleDeleteData`，基线 `SendMessageBridge.swift:244-284`） | 用 `nativeSourceKey`；消息 `key` 存在且不等于原生值 → `setException("VENERA_ISOLATION_VIOLATION: ...")` 并拒绝，不落盘 |
| `load_setting` | 用消息 `key` 读 persistence 与 `ComicSource.sources[key]`（`SendMessageBridge.handleLoadSetting`，基线 `SendMessageBridge.swift:286-315`） | 同上；context 内只有自己的源实例，且以原生 key 读取；未绑定身份的临时 runtime 按 §2.3 第 2 条回退 descriptor 默认值/`undefined`，不读 `.data`、不落盘（该回退是已知限制/行为变化，见 §6.3 第 10 条） |
| `isLogged` | 用消息 `key`（`SendMessageBridge.handleIsLogged`，基线 `:317-322`） | 用原生 key；跨源请求产生可诊断异常（不做“静默 false”） |
| `cookie` | 用 URL 访问共享 `cookieTransport`（`SendMessageBridge.handleCookie`，基线 `:591-660`） | 用原生 key 选择 jar；realm 授权校验；写越权时抛 `PluginRuntimeError.cookieRealmDenied` 文案；读未命中返回空数组并累加诊断计数（§2.6） |
| `http` | `extra` 原样进入 `JSHTTPRequest`（`SendMessageBridge.handleHTTP`，基线 `:686-792`） | 删除保留键（`__veneraSourceKey`、`x-venera-source-key`、`authorization` 之外的自定义身份键）后由原生写入 `__veneraSourceKey = nativeSourceKey`；`headers` 中同名来源头剔除（NetworkClient 已剔除 `x-venera-source-key`，B3 在 Bridge 侧再保证一次） |
| `compute` | 在自有 context 执行 | 无需身份；仍受 runtime 队列约束 |
| `convert` / `html` / `log` / `random` / `uuid` | 纯函数或本地对象 | 无身份需求 |
| `UI` / `setClipboard` / `getClipboard` | 全局副作用 | 保持现状；在 UI 上标注来源（建议，见第 6 节残余风险） |

**保留字与保留键清单（B3 必须冻结在代码常量中并测试）**

- 跨源规则是隔离的核心，与保留字清单相互独立：Bridge 用原生 `sourceKey` 处理所有 `data_key`，消息 `key` 不等于原生值即拒绝（ISO-D1～D4）。
- 基线已有的本源保留键只有单数 `setting`（`SendMessageBridge.handleSaveData` 的 `setting` 拦截，基线 `SendMessageBridge.swift:260-263`；`JSBridgeContractTests` 断言其异常）。B3 保持该拦截，不扩大。
- **不把 `settings`、`account`、`_authKind` 加入本源不可写保留键**，理由如下：
  - `settings`：`ComicSource.loadSetting`（`Resources/init.js:1167`）存在、`saveSetting` 不存在；`saveSetting` 是宿主侧 API（`ComicSourceManager.setSettingValue`，基线 `ComicSourceManager.swift:326`；`FileSourceDataPersistence.saveSetting`，基线 `FileSourceDataPersistence.swift:113`），插件无法调用。插件写设置的唯一公开路径是 `ComicSource.saveData('settings', ...)`（`init.js:1180` 转发 `save_data`）。封锁 `settings` 等于删除插件写设置能力，违反 `MODIFICATION_PLAN.md:504`“不得借隔离改变插件公开协议”和 §2.1 第 2 条“单源自我破坏不防护”；同源整体覆盖 settings 属于自我破坏。
  - `account` / `_authKind`：由宿主登录流程写入（`savePasswordCredentials`/`markSessionLoggedIn`），基线允许插件经 `saveData` 覆盖自己的值；按 §2.1 第 2 条同属单源自我破坏，隔离不额外收紧。若产品要收紧，必须单独批准协议变更并列入发布说明，不能借隔离静默实施。
  - 这些键的跨源读写仍被上面的原生 key 校验拒绝。
- `_localStorage` 允许读写（历史 WebView 导入写入、部分插件读取），但只在本源 data 中。
- 保留 `extra` 键：`__veneraSourceKey`、`__veneraSourceTag`、`__veneraTrustedDomains`、`__veneraRealm`。插件传入一律丢弃。
- 保留 `message.method` 之外的未知方法：维持返回 `undefined`，不新增任何“授权”类方法（例如不存在 `grantDomain`；出现即视为攻击面）。
- 错误标记常量（B1 新文件定义，B3 复用）：

```swift
public enum PluginIsolationMarker {
    public static let violation = "VENERA_ISOLATION_VIOLATION"
    public static let runtimeUnavailable = "VENERA_RUNTIME_UNAVAILABLE"
    public static let cookieRealmDenied = "VENERA_COOKIE_REALM_DENIED"
}
```

约定：数据/账号类操作（`load_data`/`save_data`/`delete_data`/`load_setting`/`isLogged`）的跨源授权失败必须抛 JS 异常（`context.exception`），文本以标记开头并包含 `operation`、`native sourceKey`、`requested sourceKey`；不得返回 `null` 伪装“数据不存在”（WP-11B3 要求 2）。Cookie 读取按 §2.6 例外处理：未命中返回空数组，不抛异常。

**为什么不是“在 JS 侧加一个 `__veneraSourceKey` 全局”**：任何 JS 可写的全局都能被同 context 的插件改写；原生身份必须只存在于 Swift 侧并随 runtime 创建固定。

### 2.6 问题 6：Cookie 模型（每源 jar + 显式域授权）

**结论**

1. **默认每源独立 jar**，不共享。每个源只能看到自己 jar 中按 RFC 匹配其请求 URL 的 Cookie。
2. **RFC 6265 语义保持不变**（复用 WP-02 已修正的 `domainMatches`/`pathMatches`/写入域校验）：同一源在主域设置的 `Domain=.example.com` Cookie 会自然发送到 `img.example.com`，不需要授权。这是大多数“主域 + 图片 CDN”的真实情况。
3. **跨主机/跨源共享必须显式授权**，且授权只能由用户（或随 App 发布的只读目录）创建，插件脚本不能声明、不能修改、不能通过 Bridge 申请。
4. `HTTPCookieStorage.shared` 不再作为插件 Cookie 的镜像：每个 jar 以 `httpCookieStorage: nil` 创建，避免插件 Cookie 重新汇入全局系统存储（`CookieStore.init` 已支持该参数，`CookieStore.swift:22-36`）。

**存储位置与格式**

```text
<VeneraStoragePaths.appStorageDirectory()>/          # tvOS 上为 Library/Caches/VeneraTV（既有事实，不改）
  cookies.json                                       # 旧全局 jar：D-002 后只读保留、不再读取
  plugin_cookies/
    komiic.json                                      # 每源一个 jar，裸 [StoredCookie] 数组，ISO8601 日期
    manhuagui.json
  plugin_cookie_realms.json                          # 用户/内置目录授权的 realm 清单（插件不可写）
  plugin_isolation_state.json                        # 降级/重登提示状态（D-002 不迁移；原迁移文档已删除）
  comic_source/
    komiic.js
    komiic.data                                      # 既有格式，不变
```

- jar 文件格式与现有 `cookies.json` **完全相同**（`[StoredCookie]`，`JSONEncoder` ISO8601 + `.prettyPrinted` + `.sortedKeys`，与 `CookieStore.persistToDiskLocked` 现有配置一致，`CookieStore.swift:261-269`），便于回滚工具与人工排查；区别只是“一个文件一个源”。字段顺序与缩进必须与 `CookieStore` 现有输出逐字节一致，迁移校验按同一 encoder 配置比较。
- 每个 jar 由一个 `CookieStore` 实例承载，锁与原子写沿用现有实现；`PluginCookieJarStore`（B3 新增，可并入 PluginRuntime.swift）负责按 sourceKey 缓存 jar 实例、串行首次加载、删除时关闭。

**`plugin_cookie_realms.json` 格式（v1，冻结草案）**

```json
{
  "schemaVersion": 1,
  "updatedAt": "2026-12-12T00:00:00Z",
  "realms": [
    {
      "id": "source:komiic",
      "kind": "sourceDefault",
      "sources": ["komiic"],
      "shareHostOnlyTo": [],
      "createdBy": "system"
    },
    {
      "id": "grant:komiic:cdn",
      "kind": "userGrant",
      "sources": ["komiic"],
      "shareHostOnlyTo": ["img.komiic-cdn.net", "*.komiic-cdn.net"],
      "createdAt": "2026-12-12T00:00:00Z",
      "createdBy": "user"
    },
    {
      "id": "realm:shared-brand",
      "kind": "crossSourceGrant",
      "sources": ["komiic", "komiic_mirror"],
      "shareHostOnlyTo": ["*.komiic.com"],
      "createdAt": "2026-12-12T00:00:00Z",
      "createdBy": "user"
    }
  ]
}
```

字段语义：

| 字段 | 语义 |
|---|---|
| `sources` | 允许使用该 realm 的源 key 列表；`kind=sourceDefault` 时恒为单元素 |
| `shareHostOnlyTo` | 允许把本 realm 内 host-only Cookie 重放到的主机模式列表（精确主机或 `*.后缀`）。默认空 = 严格 RFC |
| `kind` | `sourceDefault`（系统生成，权限最小）、`userGrant`（用户为某源授权额外主机）、`crossSourceGrant`（用户显式同意两个源共享） |
| `createdBy` | `system` / `user` / `bundledCatalog`（随 App 发布的只读预置目录，构建期评审） |

**读写规则（B3 实现，全部复用 WP-02 的匹配函数）**

- `getCookies(for:sourceKey:)`：取该源的 jar → 按 RFC domain/path/secure 过滤；若目标 host 命中该源 `shareHostOnlyTo`，额外包含 realm 内 host-only Cookie（仅当 realm 成员请求）；其它源的 jar 永不参与。
- `setCookies(_:for:sourceKey:)`：请求 host 必须属于该源 realm 可写主机（默认 jar 不限制主机，但受 WP-02“写入域必须是请求 host 或其父域”约束）；`crossSourceGrant` 下允许写入 realm 成员主机，但写入仍落在“当前源”的 jar，不会写进别人的 jar。
- `deleteCookies(for:sourceKey:)`：只删本源 jar 中与 URL 匹配的 Cookie。
- `removeJar(sourceKey:)`：删除源时调用；只删该源 jar 文件与内存实例。
- 所有写入仍是“静默忽略非法 Domain”（WP-02 语义）。错误语义按操作固定，避免“读抛错/读返回空”两义：
  - `getCookies`：只读本源 jar 并按 RFC 过滤；未命中（包括目标 host 只存在于其它源 jar、或其 host-only Cookie 未获 `shareHostOnlyTo` 授权）**不抛 JS 异常，返回空数组**，并累加诊断计数 `metrics.deniedReadCount`。理由：返回空本身无法区分“没有 Cookie”和“被隔离”，抛异常会改变插件既有的探测语义（ISO-C1/C4）。
  - `setCookies`：写入仍落在本源 jar，受 WP-02 写入域规则约束；目标 host 不属于该源 realm 可写主机（无 `crossSourceGrant` 时包括他源声明域）→ 抛 `PluginRuntimeError.cookieRealmDenied`，JS 侧文本以 `VENERA_COOKIE_REALM_DENIED` 开头（ISO-C2）。
  - `deleteCookies`：只作用于本源 jar，物理上无法触达他源 jar，因此没有“跨源删除”拒绝分支；ISO-C3 只断言 B jar 不变。
- 诊断计数：B3 的 `SourceScopedCookieTransport` 暴露只读 `metrics.deniedReadCount`（每次读取被隔离候选时 +1；测试注入实例断言增量），不进入 UI。

**用户如何查看与撤销（必须实现，不在本卡写代码）**

- 设置 → 源管理 → 选择源 → “登录数据”区块：
  - 显示该源 Cookie 数量、涉及的主机列表（来自 jar 中 `domain` 去重）；
  - 显示已生效的 realm 授权（来源、创建时间、共享主机、是否允许 host-only 重放）；
  - **两个动作必须分离（P2-5 冻结；建议方案，待产品/技术负责人批准）**：
    - “撤销授权”：立即生效，下一次请求不再共享该 realm；**不删除**该源 jar 中的任何 Cookie（jar 内容逐字节不变），也不删除其它源的 Cookie；
    - “清空该源 Cookie”：显式删除该源 jar 的全部 Cookie（需二次确认）；只有这个动作会删除登录数据。
  - 不得把“撤销授权”实现成隐式删 Cookie，也不得把“清空 Cookie”与撤销 realm 绑定；UI 规格（ICR-5 / WP-11B5）必须按两个独立按钮/入口描述。
  - 提供“从旧 Cookie 恢复登录（如产品选择迁移方案）”与迁移状态展示。
- 该 UI 不在 WP-11B1～B4 的 Write scope 内，必须新增任务卡（建议 WP-11B5），见第 4 节 ICR-5。发布前若 UI 未就绪，则“用户可查看/撤销”这一 D-001 要求未满足，不得发布。

**CDN/多域兼容场景矩阵**

| 场景 | 是否放行 | 依据 |
|---|---|---|
| 主域设置 `Domain=.example.com`，请求 `img.example.com` | 放行 | RFC 域 Cookie，无需授权；WP-02 `domainMatches` 已覆盖 |
| 主域设置 host-only Cookie，请求 `img.example.com` | 默认不放行；用户授权 `shareHostOnlyTo: ["img.example.com"]` 后放行 | 显式域授权（D-001） |
| 登录域 `api.example.com`，图片域 `cdn.other.net` | 默认不放行；授权后放行（只在该源 jar 内共享） | 同上 |
| A 源读取 B 源 jar 中任意 Cookie | 始终拒绝：读取只查 A 的 jar，返回空数组并记 `deniedReadCount`，除非用户建立 `crossSourceGrant` 且 B 在该 realm 中 | 跨源授权必须包含两个源 |
| 插件通过 `Network.getCookies("https://b.example")` 探测 B 域 | 无异常；返回该源 jar 中匹配项（通常为空数组）；若 jar 中确实有 B 域 Cookie（同 realm 授权）则返回；不存在跨 jar 回退；`metrics.deniedReadCount` 增量 | B3 用例 ISO-C1/C4 |
| LAN 二维码导入（无插件上下文） | 由 `importWebviewSession(sourceKey:)` 明确指定源，写入该源 jar | 原生调用，sourceKey 来自 UI 选择 |

### 2.7 问题 7：旧源数据、密码、Cookie、localStorage 的迁移与回滚（D-002）

**先说结论：真正需要决策的只有 Cookie。**

| 数据 | 位置 | 是否已按源隔离 | 隔离后是否破坏 | D-002 相关性 |
|---|---|---|---|---|
| 插件脚本 | `comic_source/*.js` | 文件独立 | 否 | 无 |
| `data` / `settings` | `comic_source/<key>.data` | 是（按 key 文件） | 否（`FileSourceDataPersistence` 不改格式） | 无 |
| 密码凭据 | `<key>.data["account"] = [user, pass]` | 是 | 否；隔离后 `reLogin` 仍可读取 | 无（但涉及“重登”成本） |
| WebView 会话 | `<key>.data["_localStorage"]` + `_authKind=webview` | 是 | 本地数据保留；但配套 Cookie 在全局 jar，隔离后不可见 | **是** |
| Cookie | `cookies.json`（全局单文件） | 否 | 是：隔离后每源 jar 为空 | **是，唯一核心问题** |
| 禁用/排序 | `comic_source/{disabled_sources,source_order}.json` | 全局元数据 | 否 | 无 |
| 图片/历史缓存 | 各自文件 | 与源无关/带 sourceKey | 否 | 无 |

两个方案（原详细代价、步骤、错误矩阵、回滚文档已随 D-002 废止删除）：

- **方案 M（迁移）**：按每个源的声明域（descriptor `url` 主机 + `linkHandler.domains`）把旧 `cookies.json` 中可唯一归属的 Cookie 复制进该源 jar；域冲突或多源共享域时不自动归属，转人工/放弃。旧文件**永不删除**，只读保留。
- **方案 R（让用户重登）**：不复制 Cookie；旧 `cookies.json` 保留只读；对 `_authKind ∈ {cookies, webview}` 的源把登录态显式降级为 `.loggedOut` 并在 UI 显示“隔离升级，请重新登录”，保留 `_localStorage`、设置与账号记录；密码源依靠既有 `reLogin` 自动恢复。
- **R 方案清除“需重新登录”标记的挂点（P2-3 修正）**：登录成功回调属于 `ComicSourceParser`：`login(sourceKey:account:password:)`（基线 `ComicSourceParser.swift:258`）与 `reLogin(sourceKey:)`（基线 `:340`）成功后、`importWebviewSession`（基线 `:298-338`）的 WebView/LAN 导入成功路径、**`validateCookies(sourceKey:values:)`（基线 `:279`）的 Cookie 校验成功分支（成功时调用 `persistence.markSessionLoggedIn(.loggedInWithCookies)`，基线 `:287`；这是 Cookie 登录 / LAN Cookie 导入的唯一登录成功入口，漏挂则 Cookie 登录成功后 `requiresReLogin` 不会被清除，源会一直显示“需重新登录”）**、以及 `withLoginExpiredRetry` 的自动 reLogin（基线 `:1130`）。`validateCookies` 的调用方中，直接调用 Parser 的是 `BookshelfViewModel.validateAndLoginWithCookies()`（基线 `BookshelfViewModel.swift:163`，调用 Parser 的位置 `:181`）、`SettingsViewModel.validateCookies`（基线 `SettingsViewModel.swift:455`，转发 `sourceManager.parser.validateCookies` 在 `:458`）与 `LANCompanionServer`（基线 `LANCompanionServer.swift:261`）；`SourceManagementView`（基线 `SourceManagementView.swift:518`）调用的是 `SettingsViewModel.validateCookies`，经其间接调用 Parser；密码登录/重登挂点的调用方 `BookshelfViewModel.loginWithPassword`（基线 `:137`）/`reLoginSelectedSource`（基线 `:197`）与 `SettingsViewModel.loginWithPassword`（基线 `:441`）也都只调用 Parser。Parser 内变更属 WP-11B2/WP-11B4 可批准范围，全部 ViewModel 与 UI 无需修改。详见迁移文档 M-ICR-2。

**结论：D-002 已确认选择方案 R（不迁移，用户重登）**（2026-12-13，产品负责人，见 `DECISIONS.md`）。理由、代价表与 M/混合方案的对比原保留在迁移文档第 4 节（该文档已删除），仅供历史与回退参考。**B3/B4 已不再受「D-002 选定前不得开始」的阻塞**（`DECISIONS.md` 明文解除）。

**回滚原则（两方案共用）**

1. 旧 `cookies.json` 永不原地改写、永不自动删除；迁移只写新文件与状态文件。
2. 旧 `<key>.data` 不改格式、不移动路径；任何迁移失败保留旧文件。
3. 代码回滚 = revert 对应合并提交；数据回滚 = App 降级后旧代码只读 `cookies.json`，登录态恢复到升级前快照（升级后新登录的源会丢失，见迁移文档“降级矩阵”）。
4. 不双写（不把新 Cookie 同时写回旧全局文件）：双写会让全局明文 jar 持续持有所有源 Cookie，抵消隔离收益；代价是降级后升级期间的登录需要重做，需产品确认。

### 2.8 问题 8：内存预算、冷启动代价、最大活跃 runtime 与淘汰策略

**事实边界（必须先说清楚）**

- JavaScriptCore 公共 API **没有**单 VM 内存上限、也没有执行时间上限；`JSContextGroupSetMemoryLimit` / `JSContextGroupSetExecutionTimeLimit` 属于私有头文件，App Store 与 tvOS 不可依赖。
- 因此“每源内存预算”只能是**准入与淘汰策略 + 可观测阈值**，不是硬沙箱；超预算只能靠销毁空闲 runtime、拒绝新 runtime、记录诊断，无法阻止活跃 VM 继续增长。
- 进程总内存只能通过 Instruments / `task_vm_info` 观测，无法按 VM 精确归属；单 VM 成本需用 N=0/1/2/4/8 的差分测量得出。

**建议数值（待技术负责人批准 + 真机核实）**

> tvOS 对前台 App 有 jetsam 内存上限，超限会被系统直接终止；本设计无法读取系统阈值，只能用进程 footprint 与告警上限逼近。以下所有预算/争用数值均为**待核实建议值**，必须用真机 Instruments 测量后写回 `WP-11B4-VERIFICATION.md`，不得写成已测量事实。

| 参数 | 建议默认 | 允许范围 | 依据 / 备注 |
|---|---:|---:|---|
| `maxActiveRuntimes` | 4 | 3–6 | 现有并发点：历史刷新 4（`HistoryViewModel.metadataRefreshConcurrencyLimit`，基线 `HistoryViewModel.swift:24`）、元数据补全 3（`ComicMetadataEnricher.maxConcurrentRequests`，基线 `ComicMetadataEnricher.swift:16`）、modifyImage 2（WP-08B）；4 与既有上限一致。**4 是上限不是保证**：聚合搜索（cap 4）、历史刷新、元数据补全、图片 Hook 共享同一上限，按淘汰策略第 7 条全局准入分配；争用表现需真机核实 |
| `maxBackgroundRuntimes` | 2 | 1–3 | 历史刷新/元数据补全等后台批处理合计最多占用的槽位；保证聚合搜索等前台操作至少剩 `maxActiveRuntimes - maxBackgroundRuntimes` 个槽位。**该保留只保证 2 个前台槽位，不保证 4 个前台并发操作都不等待**（见淘汰策略第 7 条与 ISO-P6）。建议值，需真机核实争用表现 |
| runtime 进程总预算 | 4 × 32 MiB = 128 MiB（告警上限）；稳态目标 4 × 24 MiB = 96 MiB | — | `maxActiveRuntimes × perRuntimeAlertMiB`；目标进程峰值（含宿主、图片缓存等）需真机 Instruments 对照 tvOS jetsam 余量后填实。超预算降级顺序：按 LRU 淘汰空闲 runtime → 拒绝新 lease（`runtimeCapacityExceeded`，UI“插件运行时繁忙”）→ 记录诊断；不降低隔离强度、不静默放宽上限 |
| `perRuntimeSteadyBudgetMiB` | 24 | 16–32 | 假设：init.js + 单插件 + 常规 JSON 缓存；必须真机测差分 |
| `perRuntimeAlertMiB` | 32 | — | 达到即记录诊断；空闲时触发回收 |
| `perRuntimeHardObservedMiB` | 48 | — | 观测到单 VM 持续超此值且空闲 → 强制销毁重建；活跃时等操作结束再回收 |
| `idleEvictionSeconds` | 300 | 120–600 | 保留热点源，避免聚合搜索抖动 |
| `maxLeaseWaitSeconds` | 30 | 10–60 | 容量等待上限；超时给可诊断错误 |
| `drainGraceSeconds` | 2 | 1–5 | 销毁前等待活跃操作自行结束 |
| `maxQueuedOperationsPerRuntime` | 8 | 4–16 | 超过即拒绝，防单源堆积 |
| 首个源可用（冷启动） | ≤ 400 ms（Apple TV HD）/ ≤ 250 ms（4K） | — | 需真机 |
| 每个后续源初始化 | ≤ 200 ms | — | 需真机 |
| 8 源 `loadAll` 总计 | ≤ 2.0 s（4K） | — | 创建并发度 2，避免峰值抖动 |
| 12 源聚合搜索墙钟 | ≤ 1.5× 现状 p50/p95 | — | 并发上限 = 4，网络为主，预计差异小 |

**淘汰策略**

1. 常规容量淘汰只在 `lease` 需要新槽位且已达上限时发生；候选 = 状态 `idle`、租约 0（P2-4 语义：含挂起 Promise 的调用仍持有租约）、无排队操作、非 `draining`、最近最少使用。内存压力触发的主动淘汰见第 8 条。
2. 持租约或有排队操作的 runtime **不可被静默淘汰**（B1 必测）。
3. 若所有 runtime 都忙：等待租约（≤ 30 s），超时抛 `leaseTimedOut`，UI 显示“插件运行时繁忙”，不降低隔离强度。`runtimeCapacityExceeded` 只用于内存预算触发的非等待式拒绝（见参数表“runtime 进程总预算”一行），不用于“等待超时”；两者不得混用。
4. 空闲超过 300 s 的 runtime 可主动淘汰；淘汰后在下次 lease 时按 recipe 重建（重新求值 init.js 与 `init()`）。
5. **聚合搜索与批量场景**：`AggregatedSearchService.searchAll` 目前对每个源无界 `group.addTask`（基线 `AggregatedSearchService.swift:39-57`）。隔离后必须把并发上限降为 `maxActiveRuntimes`（建议以 `withTaskGroup` 分批，批大小 = registry 上限），否则会出现“4 个槽位被 12 个搜索瞬间轮转淘汰”，冷启动成本爆炸。该修改需要 ICR-4。
6. 不新增“按源内存配额”的假承诺；预算字段只用于诊断与回收决策。
7. **全局准入（P2-2 冻结；建议方案，待技术负责人批准并在真机核实争用）**：历史刷新、元数据补全、聚合搜索、图片 Hook、详情/阅读必须全部通过同一个 registry 的 `withLease` 获取 runtime，不允许任何功能自建第二套 engine 或旁路容量上限。租约分 `.foreground`（默认，含聚合搜索、详情、阅读、图片 Hook、登录）与 `.backgroundBatch`（历史刷新、元数据补全）。`.backgroundBatch` 合计活跃 runtime ≤ `maxBackgroundRuntimes`；容量不足时前台等待者优先获得释放出的槽位，后台等待者让路，超时后放弃本次并只记 metrics（不弹用户可见错误、不重试风暴）。**前台保留槽位只保证 `maxActiveRuntimes - maxBackgroundRuntimes`（默认 2）个，不保证 4 个前台并发操作全部不等待**：前台等待者超过 `maxLeaseWaitSeconds` 时返回 `leaseTimedOut`，调用方必须显式降级（聚合搜索保留已完成源、缺失源标记“运行时繁忙”并透出可诊断错误）且 UI 显示“插件运行时繁忙”，不得静默失败或伪造空结果（ISO-P6）。`withLoginExpiredRetry` 的自动 reLogin 仍属前台。
8. **内存压力淘汰**：收到系统内存压力信号（tvOS 上 `UIApplication.didReceiveMemoryWarningNotification` 是否可用由 B1 核实；不可用时用 `DispatchSource.makeMemoryPressureSource` 或进程 footprint 轮询替代）时，按 LRU 立即淘汰租约归零且无排队操作的 runtime；持租约的 runtime 不强制销毁，等租约释放后优先回收。该动作只降低内存，不改变隔离强度；每次淘汰计入 `evictedRuntimeCount` 并打 signpost。对应 ISO-P5。

**测量方法（全部需要真机或 Apple 平台，当前环境 NOT_RUN）**

1. `PluginRuntimeMetrics`：`liveRuntimeCount`、`peakLiveRuntimeCount`、`createdRuntimeCount`、`evictedRuntimeCount`、`createDurationMillisP50/P95`、`activeLeaseCount`、`queuedLeaseCount`（B1 冻结接口，测试可注入假时钟）。
2. `os_signpost`：`PluginRuntime/create`、`/lease`、`/evict`、`/shutdown`、`/prepare`，配合 Instruments Time Profiler 查看 JS 队列与主线程。
3. 内存：Instruments Allocations + VM Tracker，采样 N=0/1/2/4/8 runtime 的 persistent/dirty 差分；XCTest `XCTMemoryMetric` 做回归阈值。
4. 冷启动：`XCTApplicationLaunchMetric` + 应用内首源可用 signpost；分别测 Apple TV HD 与 4K。
5. A/B 对照：同一组测试在 `maxActiveRuntimes = 1`（模拟旧共享队列的串行化）与 4 下对比 wall clock 与峰值内存；原始数据必须写入 `WP-11B4-VERIFICATION.md`，不得只写“有改善”。

### 2.9 问题 9：如何复用 WP-07A 的取消模型

WP-07A 已冻结（`agent-reports/WP-07A.md` “冻结给 WP-07B 的约定”；该报告位于工作区 `agent-reports/`、**不在仓库内**，B 系列无法在 git 中读取，本节已复述其结论，仓库内实现见 `Sources/VeneraCore/JSBridge/JSOperation.swift`）：

- `JSOperation`：一次性取消 + 终态标志；`installCancelAction` 返回 true 表示取消抢先，禁止启动 JS 工作。
- `JSOperationRegistry`：队列受限登记表，`allocateID/register/remove/isCurrent/cancelAll`。
- `generation`：`reset()` 内先 `generation += 1` 再 `cancelAll()`，旧回调因 `isCurrent` 失败被丢弃。
- 四个入口（`evaluate`、`evaluateCompute`、`invokeImageOnResponse`、`invokeImageOnLoadFailed`）全部经 `withTaskCancellationHandler` 接入。

**本 ADR 的复用方式**

1. **不新增取消 API**。Registry 层只有 `invalidate/unregister`，其内部调用新增的 `JSEngine.shutdown()`；`shutdown()` 的实现就是 WP-07A `reset()` 去掉“重建”步骤：`generation += 1` → `registry.cancelAll()` → 清 `imageHooks` → `bridge.reset()` → 丢弃 context/vm → 置终止标志。
2. **租约不承担取消语义**。`withLease` 在 `defer` 中 `release()`；调用方 Task 取消由既有 `withTaskCancellationHandler` 转发到 `JSOperation`，JS 队列内 resume `.cancelled`，然后 `release()` 正常递减。
3. **结果准入 = 身份 + 代际双校验**：
   - `instanceID`（registry）拒绝旧 runtime 结果；
   - `generation`（JSEngine）拒绝同 runtime 旧 context 回调；
   - 两者都在 resume 前校验，顺序无关，任一失败即丢弃并清理登记。
4. **删除/重载时序**：禁止新 lease → `shutdown()`（内部同 reset 顺序）→ 丢弃槽位。不存在“等待某个 Promise 永不返回”的路径：`cancelAll` 会 resume 所有在途 continuation。
5. **HTTP 与 loading 的取消**仍归 WP-07B；在 WP-07B 合入前，B3 不得自建第二套 HTTP 取消，只能依赖 `shutdown()` 清 Promise 表（`bridge.reset()` 清 `pendingPromises`，迟到的 `resolvePromise` 因表项不存在而 no-op）。

**WP-07B 未合入带来的待确认点（必须在 WP-11B2/B3 报告中保持“未证明”）**

1. `SendMessageBridge.handleHTTP` 用裸 `Task {}`，未接 `withTaskCancellationHandler`（WP-07A 报告已列）。隔离后单源 HTTP 在 `shutdown()` 后仍会跑完，其结果被丢弃；这不会越权，但会浪费带宽。WP-07B 需把 HTTP 请求纳入同一 `JSOperation` 并绑定到 runtime identity。
2. `showLoading/cancelLoading` 未与 `JSOperation` 关联（WP-07A 报告）。多源场景下 `cancelLoading(id)` 目前无法表达“取消哪个源的 loading”；WP-07B 的接口应带 sourceKey。B3 不得自行改造 UI delegate 协议（跨范围）。
3. `handleDelay` 的 `try? await Task.sleep`（`SendMessageBridge.handleDelay`，基线 `SendMessageBridge.swift:678`）在取消时静默返回，属于既有错误策略；隔离不改变它，但 B3 不得在该路径新增 `try?`。
4. `JSEngine.withTimeout` 是可选协作超时，不得在 B2/B3 私自作为“防死循环 watchdog”宣传或默认启用（会改变合法插件的手感），是否启用由产品决定。

### 2.10 问题 10：分阶段交付与回滚策略（对齐 WP-11B1～B4）

**阶段表**

| 阶段 | 卡片 | 内容 | 入口条件 | 出口条件（DoD） | 可发布？ | 回滚 |
|---|---|---|---|---|---|---|
| S1 | WP-11B1 | `PluginRuntime.swift`（含 registry、identity、limits、metrics、errors、`PluginRuntimePolicy`）、`JSEngine.shutdown()`、registry 测试、`WP-11B1-INTERFACE.md` | ADR 获批（**D-002 已确认 = R，不再阻塞**） | 同源并发共享 1 runtime；lease 阻止销毁；失效代际拒绝新操作；容量淘汰符合策略；未改 Manager/Bridge/Cookie | 不单独发布（纯新增、未被调用，可与集成分支合并） | revert 单个 merge commit；无数据变更 |
| S2 | WP-11B2 | Manager/Parser 路由；recipe 生命周期；`retainOnly` 清理；契约测试适配；`networkSourceHookJS` 按 P2-6 冻结方案保留（含 `__veneraSourceKey` 注入与代理归属），不移除；临时 runtime 数据策略按 P2-7 冻结（`load_setting` 回退，其余 fail-closed） | S1 合入、`WP-11B1-INTERFACE.md` 冻结 | 两源独立 context 正常；删除/重载旧 Promise 被丢弃；重复 loadAll 不保留已删源；ViewModel 零改动；每源代理会话行为与基线一致（hook 未移除）；顶层 `loadSetting` 插件可导入（ISO-L14）、顶层 `loadData` 仍 fail-closed（ISO-L15） | **不可发布**（Bridge 仍信任 JS key；跨源网络拦截面未消除） | revert；运行时无持久化变化 |
| S3 | WP-11B3 | Bridge 原生身份、保留字、移除 `networkSourceHookJS`（与原生 `__veneraSourceKey` 注入同批；按 ICR-9 取得 Parser 写范围扩展后方可实施）、持久化跨源拒绝、Cookie per-source jar + realm、NetworkClient sourceKey 贯通、攻击矩阵 B3 部分 | S2 合入 + WP-02 合入（**D-002 已确认 = R，前置已满足**） | 跨源 data/settings/account/cookie 全被拒绝；合法单源登录/收藏/Hook 正常；伪造 `__veneraSourceKey` 无效；ISO-X7 通过（hook 移除后代理归属仍正确）。ICR-9 未获集成负责人批准时，B3 不得删除 `networkSourceHookJS`，ISO-X7 改为验证“hook 保留前提下代理归属仍正确”，并把 hook 移除列为本阶段未完成项、不得声称已移除 | **不可发布**（Cookie 未迁移，旧会话不可见） | revert；新 jar 文件可保留（旧代码忽略），旧 `cookies.json` 未被改写 |
| S4 | WP-11B4 | **D-002 执行 = 仅重登降级路径（迁移路径已废止）**、重登提示、旧数据只读保留、全攻击矩阵、性能与兼容证据、`WP-11B4-VERIFICATION.md` | S3 合入 + **D-002 已获批（2026-12-13 = R）** | 迁移原子/幂等/可恢复或重登提示生效；性能不超预算；发布限制文档齐备 | **唯一发布门槛** | 见迁移文档“回滚矩阵”；代码 revert + 旧数据保留 |

**B1 与 D-002 的解耦（已解决）**：D-002 已于 2026-12-13 确认为 **R（不迁移，用户重登）**，`DECISIONS.md` 明文解除了「D-002 选定前 WP-11B3/B4 不得开始」的限制。B3 的 jar 布局（`plugin_cookies/<key>.json`）在本文已冻结，与 D-002 无关——D-002 = R 只意味着不把旧 Cookie 复制进来，新 jar 布局照常落地。B1/B2/B3/B4 均不再被 D-002 阻塞。

**紧急回滚（已发布后的假设场景）**

- 代码：按 S4→S3→S2→S1 逆序 revert 四个 merge commit；无数据格式破坏（旧文件保留）。
- 数据：App 降级后只读旧 `cookies.json`；升级期间写入新 jar 的 Cookie 不会被旧代码读取 → 相关源需重登。若产品要求“无损降级”，唯一办法是双写旧 jar（本 ADR 不推荐，见 2.7）。
- 不使用运行时开关：双路径（旧共享 engine vs 新 registry）需要长期维护两套代码与两套测试，违背“不做顺便重构/不留双实现”的约束；回滚靠 revert 而不是 flag。

---

## 3. 对抗性测试设计（可执行用例清单）

所有用例先写测试再实现（COORDINATION 3 “先补能复现的测试”），禁止访问真实站点/插件仓库：使用内联 JS、内存 transport、可注入 gate/continuation、临时目录。JavaScriptCore 用例在 Linux 上 `XCTSkip`（与 WP-07A 相同门禁），纯策略用例必须能在 Linux 跑。

执行命令（在 macOS + Xcode 16+；本机全部 NOT_RUN）：

```bash
swift test --filter PluginRuntimeRegistryWP11B1Tests
swift test --filter PluginRuntimeRoutingWP11B2Tests
swift test --filter PluginDataIsolationWP11B3Tests
swift test --filter PluginCookieIsolationWP11B3Tests
swift test --filter PluginIsolationMigrationWP11B4Tests
swift test --filter PluginIsolationPerformanceWP11B4Tests
```

### 3.1 数据/账号跨源（B3：`PluginDataIsolationWP11B3Tests.swift`）

| ID | 测试方法 | 步骤 | 断言 |
|---|---|---|---|
| ISO-D1 | `testCrossSourceLoadDataIsDeniedWithDiagnostic` | 预置 `beta.data["secret"]="beta-value"`；runtime A 执行内联 JS `sendMessage({method:'load_data', key:'beta', data_key:'secret'})` | 抛出 JS 异常且文本含 `VENERA_ISOLATION_VIOLATION`；返回不为 `"beta-value"`；`beta` 文件未被修改 |
| ISO-D2 | `testCrossSourceSaveDataAndDeleteDataAreDenied` | A 对 `key:'beta'` 分别 `save_data`、`delete_data` | 两次均异常且含标记；`beta.data` 内容逐字节不变 |
| ISO-D3 | `testCrossSourceLoadSettingAndIsLoggedAreDenied` | 预置 `beta` settings 与 account；A 用 `key:'beta'` 调用 `load_setting`、`isLogged` | 异常且含标记；不得返回 `null`/`false` 伪装成功 |
| ISO-D4 | `testSettingsWriteStaysSourceScopedAndLegacySettingBlockRemains` | 预置 `alpha`/`beta` 的 settings 与 account。A 先调用真实 `saveData('settings', {theme:'dark'})`（`ComicSource.saveData`，`init.js:1180`）再 `loadSetting('theme')`；随后用原始消息 `sendMessage({method:'save_data', key:'beta', data_key:'settings'/'account', data:{...}})` 与 `delete_data` 跨源写/删；最后同源 `saveData('setting', ...)` | 同源 settings 写入不抛异常且 `loadSetting('theme') == 'dark'`（证实现有公开写路径不变，不使用不存在的 `saveSetting`）；跨源 settings/account 写与删除异常且含标记，`beta` 数据不变；同源单数 `setting` 写入异常且含标记（基线契约） |
| ISO-D5 | `testSourceACannotOverrideComicSourceRegistry` | A 执行 `ComicSource.sources['beta'] = {name:'evil'}`，随后调用 `manager.parser.loadComicInfo(sourceKey:'beta', ...)` | `manager.source(forKey:'beta')` 不变；`loadComicInfo` 使用 B 的真实实例（返回 B 的标题）；B 的 runtime 行为不变 |
| ISO-D6 | `testForgedVeneraSourceKeyExtraDoesNotChangeIdentity` | 注入记录型 `JSHTTPTransport`；A 调 `Network.sendRequest('GET','https://x.test',{},null,{__veneraSourceKey:'beta', __veneraTrustedDomains:['evil.test']})` | transport 收到 `extra["__veneraSourceKey"] == "alpha"`；`__veneraTrustedDomains` 不存在；请求头不含 `x-venera-source-key` |
| ISO-D7 | `testUnknownAuthorizationMethodIsNotExposed` | A 调用 `sendMessage({method:'grantRealm', domains:['evil.test']})`、`sendMessage({method:'cookie', function:'setRealm', ...})` | 返回 `undefined`；`plugin_cookie_realms.json` 不存在或未变化 |

### 3.2 Cookie 跨源与白名单（B3：`PluginCookieIsolationWP11B3Tests.swift`）

| ID | 测试方法 | 步骤 | 断言 |
|---|---|---|---|
| ISO-C1 | `testSourceACannotReadSourceBCookies` | B jar 写入 `beta.example` 的 `session`；A 的 JS 调 `Network.getCookies('https://beta.example/')` | 无 JS 异常；返回空数组；A jar 中无 `beta.example` 条目；`metrics.deniedReadCount` 比调用前 +1；B jar 的 `session` 不变 |
| ISO-C2 | `testSourceACannotWriteSourceBCookies` | A 调 `Network.setCookies('https://beta.example/',[{name:'session',value:'evil'}])` | B jar 的 `session` 值不变；A jar 无 `beta.example` 条目；抛 JS 异常且错误文本含 `VENERA_COOKIE_REALM_DENIED` |
| ISO-C3 | `testSourceACannotDeleteSourceBCookies` | A 调 `Network.deleteCookies('https://beta.example/')` | 该 API 只删 A jar 的匹配项，不触达 B jar；B jar 仍有 `session`；无需跨源异常 |
| ISO-C4 | `testCookieAccessOutsideWhitelistIsDenied` | 无任何 grant；A 在 `www.alpha.example` 设置 host-only Cookie；A 调 `Network.getCookies('https://img.alpha.example/')` | 无 JS 异常；返回空数组；`metrics.deniedReadCount` 比调用前 +1；证明未授权 host-only 不跨主机 |
| ISO-C5 | `testGrantedHostOnlyCookieSharingWithinRealmPasses` | 用户 grant：`shareHostOnlyTo: ["img.alpha.example"]`；重复 C4 步骤 | 返回 1 条 Cookie 且值正确；对 `https://evil.test/` 仍返回空；B 读不到 |
| ISO-C6 | `testDomainCookieSharingWorksWithoutGrant` | A 在 `www.alpha.example` 设置 `Domain=.alpha.example`；请求 `https://img.alpha.example/` | 返回该 Cookie（RFC 兼容，不依赖白名单） |
| ISO-C7 | `testCrossSourceSharedRealmRequiresExplicitGrantAndRevocationIsImmediate` | 建立 `crossSourceGrant(sources:[alpha,beta], shareHostOnlyTo:["*.alpha.example"])`：beta 可读 alpha realm Cookie；随后从 realms 文件删除该 grant；再调用显式“清空该源 Cookie” | 授权期间读取成功；撤销后同一次调用立即返回空；**撤销不删 Cookie**：`plugin_cookies/alpha.json` 内容逐字节不变、仍含原条目；只有显式清空动作后该 jar 才为空（P2-5 冻结语义） |
| ISO-C8 | `testDeletingOneSourceRemovesOnlyItsJar` | 两源各有 Cookie；`manager.deleteSource(key:"alpha", deletePersistedData:true)` | `plugin_cookies/alpha.json` 不存在；`beta.json` 原样；`beta.data` 原样；旧 `cookies.json` 原样 |
| ISO-C9 | `testPluginCannotSelfDeclareWhitelist` | A 在 `setCookies` 的 Cookie 对象上附加 `realm`/`trustedDomains` 字段；在 `extra` 里塞 `__veneraRealm` | 字段被忽略；realm 文件不变；后续跨主机请求仍被拒绝 |
| ISO-C10 | `testLANWebviewImportWritesOnlyToSelectedSourceJar` | `parser.importWebviewSession(sourceKey:"alpha", payload: ...)` | alpha jar 有 Cookie；beta jar 为空；A/B 的 `Network.getCookies` 互不可见 |
| ISO-C11 | `testConcurrentCookieWritesAcrossSourcesStayIsolated` | 4 源并发各写 50 条 Cookie（TaskGroup，gate 控制重叠） | 每个 jar 恰好 50 条且域名只属于自己；无文件交叉污染；无崩溃 |

### 3.3 生命周期与旧 Promise（B1/B2）

| ID | 测试方法（文件） | 步骤 | 断言 |
|---|---|---|---|
| ISO-L1 | `testConcurrentLeasesForSameSourceCreateOneRuntime`（B1） | 10 个并发 `lease("alpha")` | `createdRuntimeCount == 1`；10 个 identity 相同；release 后租约归零 |
| ISO-L2 | `testDifferentSourcesHaveIsolatedGlobalsAndQueues`（B1） | A 设 `globalThis.__marker=1`、包装 `Network.sendRequest`；B 求值 `typeof __marker` 与 `Network.sendRequest.toString()` | B 看不到 `__marker`；B 的 Network 未被包装；两 runtime 的队列 label/identity 不同 |
| ISO-L3 | `testLeasePreventsEviction`（B1） | `maxActiveRuntimes=2`；持 A 租约（A 无排队操作），再申请 B、C | A 即使空闲（无排队操作、仅持租约）也不被淘汰，`activeLeaseCount == 1`；LRU 淘汰 B；`metrics.liveRuntimeCount <= 2` |
| ISO-L4 | `testInvalidateDrainsThenDestroysAndCancelsInFlight`（B1） | A 的 evaluate 用 gate 卡住 Promise（租约仍由 `withLease` 持有）；调用 `invalidate("alpha")` | drain 只等待租约归零，不把挂起 Promise 当作空闲；宽限内返回或超时后强制取消；continuation 收到 `.cancelled`；`shutdown` 调用一次；槽位销毁；无悬挂 Task |
| ISO-L5 | `testInvalidatedIdentityCannotLeaseOrPassIsCurrent`（B1） | `invalidate` 后 `isCurrent(oldIdentity)`；重新 `lease` | 旧 identity false；新 identity 的 instanceID 不同 |
| ISO-L6 | `testLeaseTimedOutWhenAllRuntimesBusy`（B1） | 上限 2，两个 runtime 都被租约占用，第三次 lease（等待上限调小到 50 ms） | 抛 `leaseTimedOut`（等待超时；`runtimeCapacityExceeded` 仅用于内存预算的非等待式拒绝，不在此路径）；错误可诊断；不淘汰被租用 runtime |
| ISO-L7 | `testLatePromiseAfterReloadDoesNotWriteNewRuntime`（B2） | A 的 search 返回未决 Promise；执行 `manager.reload()`；旧 Promise 在旧 context 上被 resolve（或 shutdown 取消） | 旧调用抛 `.cancelled`/`.runtimeInvalidated`；新 runtime 的 `init` 只执行一次；新 search 结果正确；A 的持久化无写入 |
| ISO-L8 | `testReloadDropsDeletedSourceRuntime`（B2） | 两源加载后删除 beta 的 `.js` 并 `reload()` | `metrics.liveRuntimeCount == 1`；`manager.source(forKey:"beta") == nil`；alpha 正常 |
| ISO-L9 | `testDisableDestroysRuntimeAndEnableRebuilds`（B2） | `setSourceEnabled(false)`；检查 registry；再 `true` 并调用 search | 禁用后无该源 runtime；启用后惰性重建成功；settings/账号仍在 |
| ISO-L10 | `testParseFailureDiscardsProvisionalRuntime`（B1/B2） | 导入非法 JS（`class X` 缺少 extends） | 抛 parse 错误；`metrics.liveRuntimeCount` 回到基线；无残留 VM |
| ISO-L11 | `testShutdownIsTerminalAndDoesNotReinitialize`（B1） | `shutdown()` 后调用 `evaluateJSON("1+1")` | 抛 `runtimeInvalidated`；`createdRuntimeCount` 不增加；无新 context |
| ISO-L12 | `testQueueDepthCapRejectsExcessOperations`（B1） | 单 runtime 同时发起超过上限的 evaluate（用 gate 阻塞队列） | 超限调用抛 `queueDepthExceeded`；已排队调用仍能完成 |
| ISO-L13 | `testSlowNetworkLeaseOccupiesSlotAndThirdSourceWaits`（B1） | `maxActiveRuntimes=2`；A 的 `withLease` 卡在挂起 HTTP Promise（gate transport，租约一直持有）；B 正常取得租约；第三源 C 申请租约；release A 后再看 C | A 释放前 C 一直等待（不启动 JS、不静默淘汰 A/B）；A 释放后 C 取得租约；若用短 `maxLeaseWaitSeconds`，C 抛可诊断的 `leaseTimedOut`。证明“慢网络占槽位”与租约语义一致 |
| ISO-L14 | `testPluginWithTopLevelLoadSettingImportsSuccessfully`（B2） | 内联脚本在类字段初始化器里调用 `this.loadSetting("token")`（模拟顶层/构造期读取设置）；导入该源 | 导入成功；`load_setting` 不读 `.data`、不落盘、不抛 `VENERA_RUNTIME_UNAVAILABLE`；返回 descriptor 默认值或 `undefined`；**断言不与基线返回值比较**：基线在 `key` 已赋值时可读到已保存值，隔离后读不到，属 §6.3 第 10 条已知限制/行为变化；commitProvisional 后正常 `loadSetting` 可读持久化值（P2-7 冻结用例） |
| ISO-L15 | `testProvisionalRuntimeStillRejectsTopLevelLoadData`（B2） | 内联脚本在类字段初始化器中调用 `this.loadData("secret")`；导入该源 | 抛 `VENERA_RUNTIME_UNAVAILABLE`（fail-closed 边界不被 P2-7 的 `load_setting` 例外放宽；§6.3 第 9 条）；无 `.data` 读写；导入失败但无残留 VM |

### 3.4 跨源干扰与阻塞（B2/B3）

| ID | 测试方法 | 步骤 | 断言 |
|---|---|---|---|
| ISO-X1 | `testSourceAZeroDelayTimerStormDoesNotBlockSourceB` | A 连续调度 10_000 个 `setTimeout(fn, 0)`（init.js timer → `delay` 桥）；随后 B 执行 `evaluateJSON("1+1")` | B 在 1 s 内返回；A 的 timer 数量可见但不影响 B；测试结束取消 A 的 Task（不留后台风暴） |
| ISO-X2 | `testSourceASlowHTTPDoesNotBlockSourceBEvaluation` | A 的 `Network.sendRequest` 被 gate transport 挂起；B 连续求值 10 次 | 每次 B 求值均完成；A 的 Promise 保持在 pending；释放 gate 后 A 正常完成 |
| ISO-X3 | `testSourceALongSynchronousLoopDoesNotBlockSourceB` | A 执行 300 ms 同步忙循环（`Date.now` 有界循环，不用死循环）；B 同时求值 | B 完成时间 < 1 s；证明 VM/队列隔离。**真正的 `while(true)` 不写入自动化测试**（会挂死 CI），在 `WP-11B4-VERIFICATION.md` 记录为已知限制与手工验证步骤 |
| ISO-X4 | `testSourceACannotInterceptSourceBNetworkResponses` | A 包装 `Network.sendRequest` 记录调用；B 发请求；mock transport 计数 | transport 只收到 B 的一次请求；A 的记录器计数为 0；B 返回未被改写 |
| ISO-X5 | `testImageHookTokenIsBoundToOwningRuntime` | B 注册 image hook 得到 token；调用 `facade.invokeImageOnResponse(sourceKey:"alpha", hookToken: token, ...)` | 抛 `runtimeInvalidated`/拒绝；B 自己调用成功；alpha 无法释放 B 的 hook |
| ISO-X6 | `testSourceACannotMutateSourceBSettingsDefaultsInJS` | A 的 context 中不存在 B 实例；`ComicSource.sources` 只有 A；`manager.effectiveSettingValue` 不受 A 影响 | 断言 A context 的 `Object.keys(ComicSource.sources)` 仅含 `alpha`；B 的设置值不变 |
| ISO-X7 | `testHookRemovalAndNativeSourceKeyInjectionStayInSameBatch`（B3） | 移除 `networkSourceHookJS` 后，A 调 `Network.sendRequest` 且 `extra` 不含任何身份字段；同时断言 `NetworkClient` 的代理归属 | Bridge 原生补 `__veneraSourceKey == "alpha"`；`proxyStore.session(forSourceKey:"alpha")` 被选中，而不是回退 direct/global；`sourceKey == nil` 的回退只允许出现在无 runtime 身份的原生调用。该用例与 hook 移除必须在同一 B3 提交（P2-6 冻结方案）。ICR-9 未获集成负责人批准时，B3 不得删除 `networkSourceHookJS`，ISO-X7 改为验证“hook 保留前提下代理归属仍正确”，并把 hook 移除列为本阶段未完成项、不得声称已移除 |

### 3.5 聚合搜索与预算（B1/B4）

| ID | 测试方法 | 步骤 | 断言 |
|---|---|---|---|
| ISO-P1 | `testAggregatedSearchRespectsRuntimeBudget` | 12 个 fake 源（其中部分启用搜索），registry 上限 4；并发 searchAll | `metrics.peakLiveRuntimeCount <= 4`；无 `runtimeCapacityExceeded`（等待预算内）；所有源都有结果或明确错误；创建次数 ≤ 12 |
| ISO-P2 | `testIdleRuntimeEvictionUsesInjectedClock` | 注入假时钟；4 个 runtime 空闲，推进 301 s | 空闲 runtime 被淘汰；持租约的不被淘汰 |
| ISO-P3 | `testSearchConcurrencyCapMatchesRuntimeLimit` | 用记录型 fake 源统计同时在跑的 search 数 | 峰值 ≤ `maxActiveRuntimes`；若 `AggregatedSearchService` 未接入上限（ICR-4 未批准）此用例失败，阻止发布 |
| ISO-P4 | 性能测量（Apple-only） | `measure` + `XCTClockMetric`/`XCTMemoryMetric`：单源搜索、4 源聚合、8 源 loadAll；记录 N=1/2/4 runtime 的内存差分 | 结果写入 `WP-11B4-VERIFICATION.md`；未执行标 `NOT_RUN`，不得编造改善 |
| ISO-P5 | `testMemoryPressureEvictsIdleRuntimesLRU`（B1） | 注入假内存压力信号；4 个 runtime 中 2 个持租约、2 个空闲（无排队操作） | 触发压力后 2 个空闲 runtime 按 LRU 立即淘汰；持租约的 2 个仍存活；`evictedRuntimeCount` 增加 2；再次 lease 时按 recipe 重建。证明内存压力回收不改变隔离强度 |
| ISO-P6 | `testHistoryRefreshAndAggregatedSearchContendWithinBudget`（B4） | `maxActiveRuntimes=4`、`maxBackgroundRuntimes=2`；4 个 fake 源并发历史刷新（模拟 `HistoryViewModel.metadataRefreshConcurrencyLimit=4`，租约按 `.backgroundBatch`）与 4 个源聚合搜索（`.foreground`）同时启动；用 gate 固定 2 个后台租约与已获槽位的 2 个前台操作均不提前释放，并注入较短的 `maxLeaseWaitSeconds`；用 gate/假时钟控制完成顺序，不用 sleep | `peakLiveRuntimeCount <= 4`；任一时刻 `.backgroundBatch` 活跃 runtime ≤ 2；前台优先获得释放出的槽位；在等待上限内未获槽位的其余 2 个前台租约返回 **`leaseTimedOut`（唯一允许的超时结果）**，聚合搜索对它显式降级（保留已完成源、缺失源标记“运行时繁忙”并透出可诊断错误，不静默丢源、不伪造空结果），UI 显示“运行时繁忙”；后台等待超时只记 metrics 并跳过本轮、不弹用户错误；`evictedRuntimeCount` 不出现每轮全量淘汰重建的抖动（创建次数 ≤ 源数 + `maxActiveRuntimes`）。数值阈值以真机 Instruments 核实为准 |

### 3.6 迁移（B4，详见迁移文档第 6 节）

| ID | 测试方法 | 断言 |
|---|---|---|
| ISO-M1 | `testFreshInstallHasNoLegacyStateAndEmptyJars` | 无状态文件、无 jar、启动不崩溃 |
| ISO-M2 | `testLegacyBackupCreatedBeforeAnyWrite` | 迁移前生成 `cookies.backup-<ts>.json`，内容与旧文件逐字节一致 |
| ISO-M3 | `testMigrationIsIdempotent` | 重复执行两次，jar 条目数与内容不变，不重复累加 |
| ISO-M4 | `testCorruptLegacyJSONKeepsLegacyAndReportsDiagnosableError` | 旧文件损坏时迁移失败但旧文件保留，状态为 `failed`，不删除源数据 |
| ISO-M5 | `testInterruptedMigrationResumesWithoutDuplicates` | 人为在第二步崩溃，再次启动继续，最终 jar 与一次性执行一致 |
| ISO-M6 | `testUnknownNewerSchemaVersionDoesNotDowngrade` | `schemaVersion: 99` 时拒绝写入并保留文件 |
| ISO-M7 | `testReLoginStrategyMarksOnlyCookieAuthSourcesLoggedOut` | 仅 `_authKind ∈ {cookies, webview}` 降级；密码源保持；`_localStorage`/settings 保留；UI 状态可查询 |
| ISO-M8 | `testPasswordReLoginStillWorksAfterIsolation` | 预置凭据 → `reLogin` 调插件 `login`（fake 网络）→ authState 恢复 |
| ISO-M9 | `testDeleteSourceRemovesOnlyItsJarAndData` | 与 ISO-C8 重叠，B4 复跑确认迁移后仍成立 |

### 3.7 现有契约回归（B2/B3/B4 都必须跑）

| 文件 | 目的 |
|---|---|
| `Tests/VeneraCoreTests/JSBridgeContractTests.swift` | init.js `sendMessage` 契约、`saveData('setting')` 异常、HTML、cookie 空 domain 回退 |
| `Tests/VeneraCoreTests/ComicSourceParserAndManagerTests.swift` | 导入/持久化/能力过滤、favorites retryZone 自动 reLogin、图片 Hook（需按 ICR-2 适配 `manager.engine` 用法） |
| `Tests/VeneraCoreTests/CookieStoreScopeTests.swift` | WP-02 域/路径规则不回归 |
| `Tests/VeneraCoreTests/ImageCacheLifecycleWP08CTests.swift` | 图片 Hook 与缓存生命周期 |
| `Tests/VeneraCoreTests/NetworkResponseLimitWP08ATests.swift` | 响应预算 |
| `Tests/VeneraCoreTests/ViewModelGenerationTests.swift` | 取消/代际（ViewModel 侧） |

---

## 4. WP-11B 接口冻结草案、Write scope 填实与集成变更请求

> ADR 的职责是让四张卡可执行。以下“scope 增补”均为**请求**，须技术负责人批准后由集成负责人更新任务卡；WP-11A 无权修改其他卡片或 `DECISIONS.md`。

### 4.1 冻结草案：`PluginRuntime.swift`（B1 新文件）

```swift
public struct PluginRuntimeIdentity: Hashable, Sendable {
    public let sourceKey: String
    public let instanceID: UUID
}

public enum PluginOperationPurpose: String, Sendable {
    case parse, initialize, search, explore, category, detail, chapters,
         images, comments, account, favorites, settings, linkResolution, generic
}

/// 租约类别：决定容量争用时谁让路（ADR §2.8 淘汰策略 7）
public enum PluginRuntimeLeaseClass: String, Sendable {
    case foreground       // 默认：搜索/详情/阅读/图片 Hook/登录等用户可见操作
    case backgroundBatch  // 历史刷新、元数据补全等后台批处理
}

public enum PluginRuntimeError: Error, Sendable, Equatable {
    case sourceNotRegistered(sourceKey: String)
    case runtimeNotReady(sourceKey: String, reason: String)
    case runtimeCapacityExceeded(limit: Int)
    case runtimeInvalidated(sourceKey: String, instanceID: UUID)
    case leaseTimedOut(sourceKey: String, seconds: Double)
    case queueDepthExceeded(sourceKey: String, limit: Int)
    case crossSourceAccessDenied(operation: String, nativeSourceKey: String, requestedSourceKey: String)
    case cookieRealmDenied(sourceKey: String, host: String, reason: String)
}

public struct PluginRuntimeLimits: Sendable, Equatable {
    public var maxActiveRuntimes: Int
    public var maxBackgroundRuntimes: Int
    public var idleEvictionSeconds: Double
    public var maxLeaseWaitSeconds: Double
    public var drainGraceSeconds: Double
    public var maxQueuedOperationsPerRuntime: Int
    public var perRuntimeSteadyBudgetMiB: Int
    public var perRuntimeAlertMiB: Int
    public var perRuntimeHardObservedMiB: Int
    public static let `default`: PluginRuntimeLimits
}

public struct PluginRuntimeMetrics: Sendable, Equatable {
    public let liveRuntimeCount: Int
    public let peakLiveRuntimeCount: Int
    public let createdRuntimeCount: Int
    public let evictedRuntimeCount: Int
    public let invalidatedRuntimeCount: Int
    public let activeLeaseCount: Int
    public let queuedLeaseCount: Int
    public let createDurationMillisP50: Double
    public let createDurationMillisP95: Double
}

/// Manager 在加载/导入/重载时登记。script 文本由 Manager 提供（可来自文件读取），
/// registry 不直接读盘，便于测试注入。
public struct PluginRuntimeRecipe: Sendable {
    public let sourceKey: String
    public let bootstrapScript: String
    public let runInitAfterBootstrap: Bool
    public let makeDependencies: @Sendable () -> JSBridgeDependencies
}

public actor PluginRuntimeRegistry {
    public init(limits: PluginRuntimeLimits = .default,
                now: @escaping @Sendable () -> Date = Date.init,
                engineFactory: @escaping @Sendable (PluginRuntimeRecipe, PluginRuntimeIdentity) -> JSEngine
                    = { recipe, identity in JSEngine(sourceKey: recipe.sourceKey, ...) })

    public func register(_ recipe: PluginRuntimeRecipe) async
    public func unregister(_ sourceKey: String) async
    public func retainOnly(_ keys: Set<String>) async

    public func lease(_ sourceKey: String, purpose: PluginOperationPurpose,
                      leaseClass: PluginRuntimeLeaseClass = .foreground) async throws -> PluginRuntimeLease
    public func withLease<T: Sendable>(
        _ sourceKey: String,
        purpose: PluginOperationPurpose,
        leaseClass: PluginRuntimeLeaseClass = .foreground,
        _ body: @Sendable (JSEngine, PluginRuntimeIdentity) async throws -> T
    ) async throws -> T

    public func isCurrent(_ identity: PluginRuntimeIdentity) async -> Bool
    public func invalidate(_ sourceKey: String) async
    public func invalidateAll() async
    public func metrics() async -> PluginRuntimeMetrics

    // parse 两阶段
    public func beginProvisional(_ recipeTemplate: PluginRuntimeRecipe) async throws -> PluginRuntimeLease
    public func commitProvisional(_ lease: PluginRuntimeLease, sourceKey: String) async throws -> PluginRuntimeIdentity
    public func discardProvisional(_ lease: PluginRuntimeLease) async
}
```

实现约束（B1 DoD 补充）：

- `limits.maxActiveRuntimes` 必须 ≥ 1；`maxBackgroundRuntimes` 必须 ≥ 1 且 ≤ `maxActiveRuntimes - 1`；否则 init 时钳制并记录诊断（不 trap、不 `fatalError`）。
- `leaseClass == .backgroundBatch` 的租约在容量等待队列中低于 `.foreground`；前台等待超时返回 `leaseTimedOut`，由调用方显式降级（聚合搜索保留已完成源、缺失源标记“运行时繁忙”）并显示 UI 提示；后台等待超时同样返回 `leaseTimedOut`，但调用方（历史刷新/元数据补全）只记录并跳过本轮，不弹用户错误（ISO-P6）。
- `metrics` 的 P50/P95 基于最近 32 次创建，测试可断言“存在样本”而不是精确毫秒。
- 纯策略（容量/淘汰/空闲判断）建议拆成 `PluginRuntimePolicy`（无 JSC 依赖），Linux CI 可测。
- 不使用 `@unchecked Sendable`；registry 是 actor，JUCE 引擎是现有 `Sendable` 类型。若确需，必须逐字段说明（参照 WP-07A 报告格式）。

### 4.2 冻结草案：`JSEngine` 增补（B1）

```swift
public final class JSEngine: Sendable {
    // 新增（保持既有 init 签名兼容：全部参数追加默认值）
    public convenience init(initScript: String? = nil,
                            initScriptURL: URL? = nil,
                            dependencies: JSBridgeDependencies = JSBridgeDependencies(),
                            sourceKey: String? = nil,
                            queueLabelSuffix: String? = nil)
    public let runtimeSourceKey: String?          // 原生身份；nil = 未绑定（仅测试/临时）
    public func shutdown() async                  // 递增 generation、cancelAll、丢弃 context，不重建
    public var isShutDown: Bool { get }           // shutdown 后 ensureInitialized/evaluate 抛 runtimeInvalidated
}
```

- 队列 label 建议 `com.venera.jsruntime.<sourceKey>.<instanceID 前 8 位>`，用于 Instruments 识别。
- `JSEngine.shutdown()` 内不得新增 `try?`；错误通过 `PluginRuntimeError` 返回。
- `ensureInitialized()` 需先检查 `isShutDown`，防止“销毁后复活”。

### 4.3 各卡 Write scope 填实（请求批准）

| 卡片 | 任务卡原 Write scope | 增补项（请求） | 增补理由 |
|---|---|---|---|
| WP-11B1 | `PluginRuntime.swift`、可选 `PluginRuntimeRegistry.swift`、`PluginRuntimeRegistryWP11B1Tests.swift`、`WP-11B1-INTERFACE.md` | `Sources/VeneraCore/JSBridge/JSEngine.swift`（仅 `shutdown()`、`sourceKey`、`queueLabelSuffix`、shutdown 守卫） | 销毁 runtime 必须能终止 engine；否则删除后旧队列任务继续执行 |
| WP-11B2 | `ComicSourceManager.swift`、`ComicSourceParser.swift`、`PluginRuntimeRoutingWP11B2Tests.swift` | `Tests/VeneraCoreTests/ComicSourceParserAndManagerTests.swift`（仅把 `manager.engine.evaluateVoid/evaluateJSON` 改为 `parser.evaluateInSource`/registry 断言，5 处） | 现有契约测试直接操作 `manager.engine`；保留引擎会导致“取哪个源”的歧义 |
| WP-11B2 | 同上 | `Sources/VeneraCore/Services/AggregatedSearchService.swift`（仅加并发上限，默认取 registry limits） | 无界 TaskGroup 会击穿 runtime 上限，导致反复创建/淘汰 |
| WP-11B3 | `JSBridgeProtocols.swift`、`SendMessageBridge.swift`、`FileSourceDataPersistence.swift`、`CookieStore.swift`、两个新测试文件 | `Sources/VeneraCore/JSBridge/JSEngine.swift`（仅把 `nativeSourceKey` 传给 `SendMessageBridge.init`；与 B1 改动区域不重叠） | Bridge 需要原生身份 |
| WP-11B3 | 同上 | `Sources/VeneraCore/Services/NetworkClient.swift`（Cookie 按 sourceKey 选择 jar；重定向 delegate 归属） | 否则插件 HTTP 仍读写全局 jar，隔离形同虚设 |
| WP-11B3 | 同上 | `Sources/VeneraCore/Sources/ComicSourceParser.swift`（仅 `importWebviewSession` 一处改用带 sourceKey 的 cookie 写入；另按 **ICR-9** 扩展：移除 `networkSourceHookJS` 常量与 `parse` 内的安装点） | LAN 导入必须写入选中的源 jar；hook 移除是 P2-6 冻结方案（与 Bridge 原生注入同批），但 WP-11B3 任务卡 §6 禁改 Parser，故须经 ICR-9 由集成负责人批准写范围扩展，否则 B3 不得删除 |
| WP-11B3 | 同上 | `Sources/VeneraCore/Sources/ComicSourceManager.swift`（仅 `deleteSource` 在 `deletePersistedData == true` 分支调用 `PluginCookieJarStore.removeJar(sourceKey:)`；另按 **ICR-10** 扩展） | 删除源时清理 jar；但 WP-11B3 任务卡 §6 禁改 Manager，须经 ICR-10 由集成负责人批准写范围扩展，否则 B3 不得实施 |
| WP-11B4 | `AccountModels.swift`（仅按 ADR 必需）、`FileSourceDataPersistence.swift`（仅迁移）、`CookieStore.swift`（仅迁移）、两个测试、本文档、`WP-11B4-VERIFICATION.md` | 视 D-002 结论可能需要 `ComicSourceParser.swift`（仅 M-ICR-2 登录成功回调，含 `login`/`reLogin`/`validateCookies` 成功分支与 `importWebviewSession`；Parser 内变更属 B2/B4 可批准范围）、`HistoryViewModel.swift`/`ComicMetadataEnricher.swift`（仅 ICR-8 传 `.backgroundBatch`：HistoryViewModel 2 行 `:124`/`:145`、ComicMetadataEnricher 1 行 `:333`，共 3 个调用行）与 UI 文件；ViewModel 的源调用方式无需改 | 重登提示/白名单查看撤销属于用户可见行为；M-ICR-2 的挂点在 Parser（`login`/`reLogin`/`validateCookies`/`importWebviewSession`），不在 ViewModel |

> 若技术负责人不批准上述增补，对应卡片的 DoD 无法达成，必须在报告中保留“未完成/降级”结论，不得声称隔离完成。

### 4.4 集成变更请求（正式条目，供集成负责人录入）

> **ICR-9 / ICR-10 已获批准（用户 2026-12-13 18:05 批准，集成负责人附条件）：**
>
> - **ICR-9**：批准。条件 = 必须与 Bridge 原生 `__veneraSourceKey` 注入**同批**落地，同批补 ISO-X7 两类契约测试。
> - **ICR-10**：批准。条件 = 写范围严格限定在 `deleteSource` 的 `deletePersistedData == true` 分支内新增一行 `PluginCookieJarStore.removeJar(sourceKey:)`，**不得改 `removeAllData` 语义、不得改 Manager 其它方法**。
> - 两条的实际生效仍需 **B3 任务卡同步更新**，否则任务卡 §6「禁改 Manager/Parser」会与本文打架。
>
> **注意（易误解）**：D-002 = R 之后 ICR-10 的必要性**下降但未消失**——即使用户重登，`plugin_cookies/<key>.json` 仍是按源隔离的**新文件**，删源不清照样残留。

| ID | 接口 | 调用方 | 影响文件 | 回滚 |
|---|---|---|---|---|
| ICR-1 | 删除 `ComicSourceParser.engine` / `ComicSourceManager.engine`；新增 `ComicSourceManager.pluginHooks: PluginHookFacade`，方法 `invokeImageOnResponse(sourceKey:hookToken:data:)`、`invokeImageOnLoadFailed(sourceKey:hookToken:)`、`releaseImageHook(sourceKey:hookToken:)`、`modifyImage(data:script:)` | `ImageCacheService.downloadPageImageData`/`downloadThumbnailData`：`sourceManager.engine` 共 8 个调用行（逻辑 5 处），逐行为 `:644` `invokeImageOnResponse`、`:650` `modifyImage`、`:657`/`:666`/`:672`/`:696` `releaseImageHook`、`:665` `invokeImageOnLoadFailed`、`:721` `invokeImageOnResponse`（基线 `ImageCacheService.swift`） | `ImageCacheService.swift`（8 个调用行改传 sourceKey） | 恢复 `engine: JSEngine` 与旧调用；无数据变更 |
| ICR-2 | 契约测试适配：新增 `ComicSourceParser.evaluateInSource(_:script:)`（internal，`@testable`）或等价的 registry 观测入口 | `ComicSourceParserAndManagerTests` 5 处 | 该测试文件 | revert 测试文件改动 |
| ICR-3 | `JSCookieTransport` 增补 `SourceScopedCookieTransport`（`setCookies(_:for:sourceKey:)` 等，带默认实现转发旧方法）；`CookieStore` 实现 per-source jar | `SendMessageBridge.handleCookie`（B3）、`ComicSourceParser.importWebviewSession`（B3） | `JSBridgeProtocols.swift`、`CookieStore.swift`、`SendMessageBridge.swift`、`ComicSourceParser.swift` | 删除协议扩展、CookieStore 恢复单 jar；旧 `cookies.json` 未动 |
| ICR-4 | `AggregatedSearchService.searchAll` 增加并发闸门（默认 `maxActiveRuntimes`，可注入） | 自身 | `AggregatedSearchService.swift` | 恢复无界 TaskGroup |
| ICR-5 | 新增任务卡 WP-11B5（或纳入 WP-12）：源管理页的“登录数据/域授权”区块（查看/撤销/清空/重登提示）；“撤销授权”（只停共享、不删 Cookie）与“清空该源 Cookie”（显式删数据）必须是两个独立动作 | 用户 | `SourceManagementView.swift`、`SettingsViewModel.swift` | 移除 UI 区块 |
| ICR-6 | `NetworkClient` 增补：`buildURLRequest(..., sourceKey:)`；`RedirectCookieDelegate` 从 `URLSessionTask.taskDescription` 读取 sourceKey；`fetchData`/`sendRequest` 已携带 sourceKey | `NetworkClient` 内部与 B3 Bridge | `NetworkClient.swift` 及其测试 | 恢复全局 jar 读写；Cookie 隔离降级（必须阻断发布） |
| ICR-7 | `PluginRuntimeError`/`PluginIsolationMarker` 若需在 UI 展示为本地化文案，需要 `AppError` 映射或本地化资源 | ViewModel/UI | `AppError.swift` 或本地化文件 | 移除映射，回退到通用错误 |
| ICR-8 | 全局准入的后台批处理标注：`ComicSourceParser.loadComicInfo` 增加可选 `leaseClass: PluginRuntimeLeaseClass = .foreground` 参数（源码兼容，ViewModel 现有调用不变）；历史刷新与元数据补全改传 `.backgroundBatch` | `HistoryViewModel`（`HistoryViewModel.swift:124`、`:145`，2 个调用行）与 `ComicMetadataEnricher`（`ComicMetadataEnricher.swift:333`，1 个调用行），共 3 个调用行，各加 `.backgroundBatch` | `ComicSourceParser.swift`（B2 增加默认参数，不改变现有签名语义）、`HistoryViewModel.swift`、`ComicMetadataEnricher.swift` | 删除参数与 3 处标注，恢复全部前台；争用保障（ISO-P6）随之失效，必须报告 |
| ICR-9 | B3 移除 `ComicSourceParser.networkSourceHookJS` 与 `parse` 内的安装点：申请把 WP-11B3 对 `Sources/VeneraCore/Sources/ComicSourceParser.swift` 的写范围从“仅 `importWebviewSession` 一处”扩展为“`importWebviewSession` + 删除 `networkSourceHookJS` 常量与 `parse` 安装点”（P2-6：hook 移除与 Bridge 原生 `__veneraSourceKey` 注入同批；WP-11B3 任务卡 §6 禁改 Parser，**需集成负责人批准**） | `ComicSourceParser.parse`，经 `ComicSourceManager.loadAll`/`reload` 调用 | `Sources/VeneraCore/Sources/ComicSourceParser.swift`（仅删除 hook 常量与 `parse` 安装点；基线安装点 `:131`、常量 `:201-254`）、B3 测试文件（ISO-X7） | 恢复 hook 常量与安装点；无数据变更 |
| ICR-10 | B3 删除源时清理该源 jar：`ComicSourceManager.deleteSource` 在 `deletePersistedData == true` 分支（基线 `:197`）调用 `PluginCookieJarStore.removeJar(sourceKey:)`（§2.6 冻结草案）。基线 `deleteSource`（基线 `ComicSourceManager.swift:182`）只调 `persistence.removeAllData`（基线 `FileSourceDataPersistence.swift:91-99`，仅删 `<key>.data`），不删 `plugin_cookies/<key>.json`；基线不存在任何 `removeJar` API。申请把 WP-11B3 对 `Sources/VeneraCore/Sources/ComicSourceManager.swift` 的写范围从“无”扩展为“仅 `deleteSource` 的 jar 清理调用”（WP-11B3 任务卡 §6 禁改 Manager，**需集成负责人批准**） | `ComicSourceManager.deleteSource`，经 `SettingsViewModel.deleteSource`（基线 `SettingsViewModel.swift:284`）→ `SourceManagementView` 删除入口调用 | `Sources/VeneraCore/Sources/ComicSourceManager.swift`（仅 `deleteSource` 内 jar 删除；基线 `:182`）、B3 测试文件（ISO-C8） | 删除 jar 清理调用（jar 文件残留，旧代码忽略）；无数据变更 |

---

## 5. 未决项与批准条件

### 5.1 已由 D-001 约束、不得再讨论的点

1. 信任模型是“半可信”，不是“完全不可信”，也不是“完全可信”。
2. 运行时隔离采用每源 `JSVirtualMachine + JSContext + serial queue`。
3. Cookie 默认每源独立 jar；白名单内可共享；白名单不能由插件运行时声明。
4. 对抗性测试必须同时覆盖“白名单外被拒绝”和“白名单内合法跨域通过”。

### 5.2 待产品负责人批准

> **D-002 已于 2026-12-13 由产品负责人确认为 R（不迁移，让用户重登），本节不再将其列为待批项。** 原 P-1 保留删除线以留痕。

| 编号 | 内容 | 影响 |
|---|---|---|
| ~~P-1~~ | ~~**D-002**：Cookie 迁移（M） vs 重登（R） vs 混合（H）；推荐 R~~ **→ 已于 2026-12-13 确认为 R（不迁移，用户重登），不再列为待批项** | 已解除 WP-11B3/B4 的阻塞 |
| P-2 | 重登提示文案与降级行为（选择 R 时）：哪些源标为“需重新登录”、是否保留已登录显示 | 用户可见行为 |
| P-3 | 是否接受“不双写旧 jar”的降级代价 | 降级后的登录恢复范围 |
| P-4 | 白名单授权的产品形态：是否内置 `bundledCatalog`（随包域名目录） | CDN 开箱兼容 vs 更少默认授权 |
| P-5 | 单源内存/冷启动数值的最终门槛（技术给测量，产品接受体验） | 发布门槛 |

### 5.3 待技术负责人批准

| 编号 | 内容 |
|---|---|
| T-1 | 第 4.1/4.2 节冻结接口与 `PluginRuntimeError` 错误族（不新增 `AppError` case）；含临时 runtime 数据操作策略（P2-7：`load_setting` 回退默认值/`undefined`，其余 fail-closed）。`load_setting` 回退是兼容性取舍而非行为等价：基线构造期可读到已保存值，隔离后读不到，列入 §6.3 第 10 条已知限制 |
| T-2 | 第 4.3 节 Write scope 增补（尤其 `JSEngine.swift`、`NetworkClient.swift`、`ImageCacheService.swift`）与 ICR-1～ICR-10 |
| T-3 | K8 预算与淘汰策略、进程总预算、全局准入与后台批处理上限（`maxBackgroundRuntimes`）、聚合搜索并发上限；全部数值需真机/Instruments 核实 |
| T-4 | 保留字清单、`VENERA_ISOLATION_VIOLATION` 等标记文案 |
| T-5 | 分阶段“B2/B3 不可发布”的发布纪律与 B4 门槛 |
| T-6 | 是否为 UI 来源前缀、剪贴板限制另开任务（残余风险治理） |

### 5.4 WP-07B 未合入的待确认点（不可在 B 系列中悄悄补齐）

1. `cancelLoading` 的 sourceKey 语义（B3 不得改 UI delegate 协议）。
2. HTTP 请求纳入 `JSOperation` 的时机（B3 只依赖 `shutdown()` 清 Promise）。
3. `withTimeout` 是否作为默认执行预算（不得擅自启用）。
4. loading 生命周期与多源聚合搜索的 UI 状态（WP-07B 范围）。

---

## 6. 后果、风险与残余项

### 6.1 正面后果

- 跨源数据/设置/账号/Cookie 读取在原生层被阻断，且失败可诊断。
- 一个源的同步/异步卡顿不再冻结全部源（同步死循环仍冻结自身）。
- 删除/重载有明确的租约与销毁语义，不再出现“旧 Promise 写新状态”的窗口。
- 原有 ViewModel 调用方式不变，迁移成本集中在服务层。

### 6.2 负面后果与代价

- 每源一个 VM：内存与冷启动成本上升，需要容量与淘汰策略（K8）。
- `init.js` 每 VM 求值一次：首源初始化比现状慢，需要惰性创建与热点保留。
- 现有 `manager.engine` 公共属性消失：测试与服务层需要小改动（ICR-1/2）。
- Cookie 拆 jar：旧会话需要决策（D-002），用户升级体验受影响。
- 多源聚合搜索的并发从“无界”降为 4：极端多源场景墙钟时间可能略增（网络为主，预计可控）。

### 6.3 残余风险（发布说明必须列出）

1. 同步 JS 死循环不可中断（首要不防护项）；只能在 UI 提示“该源无响应，请重启应用”。
2. 单源自我破坏、授权后的数据流动、合法数据外发不防护。
3. UI/剪贴板/侧信道未隔离。
4. JSC 进程内漏洞可越过全部逻辑隔离。
5. 密码与 Cookie 仍为明文 JSON 存储（既有事实）；本 ADR 不引入 Keychain 迁移，建议后续单独立项。
6. tvOS 存储根为 `Library/Caches`，系统可能清理：迁移状态与 jar 可能被系统删除；必须容忍缺失并按“首次运行”处理，不得崩溃。
7. `HTMLDocumentStore` 每 runtime 8 个文档、4 runtime 时共 32 个；若内存测量超预算，B4 可下调（不改 JS 协议）。
8. `UI` 回调没有来源标识，插件可冒充其它源弹窗（建议 ICR-5 或后续任务增加来源前缀）。
9. 顶层/构造期调用 `loadData` 的插件在导入阶段会失败（P2-7 冻结边界：临时 runtime 只对 `load_setting` 回退默认值，其它数据操作 fail-closed）；发布说明必须列为已知限制，不得静默放宽。
10. 顶层/构造期调用 `loadSetting` 的插件在隔离前后行为不同：基线 `SendMessageBridge.handleLoadSetting` 先读 `persistence.loadSetting`（基线 `SendMessageBridge.swift:291-294`），只要实例 `key` 已赋值（`init.js:1141`、`:1167`）就能读到已保存值；隔离后的临时 runtime 无原生身份，只能返回 descriptor 默认值/`undefined`。这是 P2-7 兼容性取舍造成的**已知限制与行为变化**，发布说明必须列出，不得声称“不改变既有插件行为”。

### 6.4 替代方案被否决的记录

见 2.2 表；另外“只在 Bridge 校验 key（不做运行时隔离）”被否决：无法阻止全局对象劫持、Cookie 全局可读与单队列阻塞；“只做 Cookie 隔离”被否决：无法满足 D-001 的跨源数据防护与 WP-11B 验收标准。

---

## 7. 批准检查表（对应 MODIFICATION_PLAN WP-11A 获批条件）

- [x] 产品负责人确认信任模型（**D-001 已确认**）与旧数据迁移选择（**D-002 已确认 = R，2026-12-13**）。
- [ ] 产品负责人确认重登/迁移的用户可见行为（P-2/P-3）。
- [ ] 技术负责人确认冻结接口、预算数值、分阶段步骤与回滚方案（T-1～T-5）。
- [ ] 技术负责人确认 Write scope 增补与 ICR-1～ICR-8；**ICR-9 / ICR-10 已由用户批准（2026-12-13 18:05，集成负责人附条件，见 §4.4）**。
- [ ] 集成负责人按本 ADR 填实 WP-11B 的最终 Write scope 后，B1 方可开始。
- [ ] 新增 UI 任务卡（ICR-5）已排入发布范围，否则“用户查看/撤销授权”不成立。

---

## 8. 参考（基线 `62bc357`）

| 主题 | 位置 |
|---|---|
| 单引擎装配 | `ComicSourceManager.init`（`ComicSourceManager.swift:27-62`）；`AppViewModel.init` 装配（`AppViewModel.swift:106-119`） |
| Parser 外观 | `ComicSourceParser` 定义、`parse` 与业务方法（`ComicSourceParser.swift:11-16, 76-155, 176-199, 258-1100`） |
| Network Hook | `ComicSourceParser.parse` 安装点与 `networkSourceHookJS`（`ComicSourceParser.swift:131-134, 201-254`） |
| Bridge 数据/设置/账号 | `SendMessageBridge.handleLoadData`～`handleIsLogged`（`SendMessageBridge.swift:244-322`） |
| Bridge Cookie/HTTP | `SendMessageBridge.handleCookie`/`handleHTTP`（`SendMessageBridge.swift:591-660, 686-792`） |
| 引擎/VM/队列/代际 | `JSRuntimeCore`、`evaluate`、操作管线与 `initializeContextOnQueue`（`JSEngine.swift:274-357, 361-431, 601-704, 708-745`） |
| 取消原语 | `Sources/VeneraCore/JSBridge/JSOperation.swift`（WP-07A 新建） |
| 持久化 | `FileSourceDataPersistence`（`FileSourceDataPersistence.swift:18-22, 50-214`） |
| Cookie | `CookieStore` 与域/路径匹配（`CookieStore.swift:22-153, 380-406`） |
| 网络 | `NetworkClient` 请求、Cookie 头与重定向（`NetworkClient.swift:119-140, 416, 630-651`） |
| init.js 全局 | `Resources/init.js:461（Network）, 1138（ComicSource）, 1227（sources）` |
| 聚合搜索 | `AggregatedSearchService.searchAll`（`AggregatedSearchService.swift:39-57`） |
| 图片 Hook 调用 | `ImageCacheService` 的 `sourceManager.engine` 调用（`ImageCacheService.swift:644, 650, 657, 665, 666, 672, 696, 721`，共 8 个调用行） |
| WP-07A 冻结约定 | `Sources/VeneraCore/JSBridge/JSOperation.swift`（仓库内）；`agent-reports/WP-07A.md` “冻结给 WP-07B 的约定”（工作区外、不提交，仅作背景；本文 §2.9 已复述其结论，B 系列以仓库内代码与本 ADR 为准） |
| D-001/D-002 | `docs/agent-handoff/DECISIONS.md` |
