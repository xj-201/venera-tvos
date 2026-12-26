# Venera tvOS 修改计划（多模型拆分执行版）

> 基准提交：`c7f04125b34bbf071db7130e5fc5c1ead5868041`
> 上游仓库：<https://github.com/xj-201/venera-tvos>
> 文档版本：2026-12-11
> 用途：将不同工作包交给不同模型或开发者实现，再由集成负责人统一验收。
>
> 细粒度执行版：WP-07 及后续重任务以 [agent-handoff/README.md](agent-handoff/README.md) 中的独立任务卡为准。

---

## 0. 执行约束（每个执行模型都必须阅读）

### 0.1 产品边界

1. 保留 tvOS 18.0+、Swift 6、SwiftUI/UIKit 混合阅读器架构。
2. 保持纯在线阅读；不要新增离线下载或 WebDAV 同步。
3. 保持现有 Venera `.js` 插件兼容协议；有效插件的正常行为不得因安全修复被静默改变。
4. 保留现有代理设置、LAN 扫码助手、每源账号书架、三种阅读模式。
5. 公共方法签名优先保持兼容。确需修改时，列出调用方和迁移方式。
6. 不做全仓格式化、无关重命名、依赖升级或“顺便重构”。

### 0.2 分支与文件归属

1. 每个工作包使用独立 worktree 和分支，基于基准提交或指定依赖结果。
2. 分支命名：`wp/<任务号>-<短名称>`，例如 `wp/WP-01-js-boundary`。
3. **只能修改所属工作包的 Write scope。** Read scope 不构成写权限。
4. 测试文件按任务号新建，避免多个模型修改同一既有测试文件。
5. 若必须修改范围外文件，先停止该部分并提交“集成变更请求”，不要直接扩大范围。
6. 文件重叠的任务已通过依赖串行化，不得跳过依赖并行修改。
7. 不直接推送 `main`，不 rebase 别人的任务分支，不替其他工作包修测试。

### 0.3 通用工程要求

- 遵循现有代码风格、`Sendable`、actor 和 `@MainActor` 约束。
- 不新增 `try!`、`fatalError`、不必要的强解包、`@unchecked Sendable` 或无说明的 `Task.detached`。
- 不用 `try?` / 空 `catch` 吞掉新增路径的错误。
- 安全和取消修复必须覆盖异常路径。
- 测试不访问真实漫画网站或插件仓库；使用内联 JS、mock transport 和本地录制数据。
- 不在 Linux 环境声称完成 Apple 平台编译或 tvOS 真机验证。
- 每个任务先补能复现问题的测试，再实现；如基础设施不适合，说明原因并提供最小替代验证。
- 最后检查 `git diff --check`，提交精确测试命令和结果。

### 0.4 通用测试命令

在 macOS + Xcode 16+ 环境执行：

```bash
swift test
swift test --filter <本任务测试类名>
xcodegen generate
xcodebuild build \
  -project VeneraTV.xcodeproj \
  -scheme VeneraTV \
  -sdk appletvos \
  -configuration Release \
  CODE_SIGNING_ALLOWED=NO
```

环境不支持时标记 `NOT_RUN` 及原因，不得写“通过”。

### 0.5 可直接复制给执行模型的通用提示词

```text
请实现仓库 docs/MODIFICATION_PLAN.md 中的 <WP-XX>。
先阅读第 0 节和该任务完整任务卡，再阅读相关源码与测试。
基于指定提交/依赖分支建立独立 worktree，只修改 Write scope。
先添加能复现问题的测试，再实现；不要扩大功能或修改其他任务文件。
若遇到跨范围接口变更，停止该部分并输出集成变更请求。
完成后运行任务要求的测试，检查 git diff --check，并按第 16 节格式交付。
不要声称执行了当前环境不支持的 Swift/Xcode/tvOS 测试。
```

---

## 1. 总体分批与依赖

### 1.1 批次总览

| 批次 | 可并行任务 | 目标 |
|---|---|---|
| Wave 1 | WP-01、WP-02、WP-03、WP-04、WP-05、WP-06、WP-09 | 无写范围冲突，先修确定性崩溃、竞态和局部性能问题 |
| Wave 2 | WP-07、WP-08 | 统一取消、网络和图片资源安全；两者可并行 |
| Wave 3 | WP-10、WP-11A | LAN 安全加固；插件隔离只做设计评审 |
| Wave 4 | WP-11B、WP-12 | 插件隔离按批准 ADR 实施；可选 UX 收尾 |
| Wave 5 | WP-13、WP-14 | 文档、CI、全量集成与真机验收 |

依赖摘要：

```text
WP-01 ─┬─> WP-07 ───────────────┐
       └─> WP-08 ──> WP-10      ├─> WP-11A ──> WP-11B ─┐
WP-02 ───────────────────────────┘                       │
WP-03 / WP-04 / WP-05 / WP-06 / WP-09 ───────────────────┤
                                                          ├─> WP-13 ─> WP-14
WP-04 + WP-05 + WP-09 ─────────────────> WP-12(可选) ────┘
```

### 1.2 任务索引

| ID | 标题 | 优先级 | 规模 | 依赖 |
|---|---|---:|---:|---|
| WP-01 | JS 数值与递归边界安全 | P0 | M | 无 |
| WP-02 | Cookie 规范与写入范围 | P0/P1 | M | 无 |
| WP-03 | ViewModel 请求代际与乱序保护 | P1 | M | 无 |
| WP-04 | 阅读器退出、图片与异步视图生命周期 | P1 | M | 无 |
| WP-05 | 分类与焦点状态稳定性 | P1 | M | 无 |
| WP-06 | 设置页 I/O 与历史写入放大 | P1/P2 | M | 无 |
| WP-09 | 条漫窗口和布局性能 | P1 | L | 无，最终与 WP-04 集成 |
| WP-07 | JS 取消、Promise 与 loading 生命周期 | P0/P1 | L | WP-01 |
| WP-08 | 网络、图片像素与缓存资源上限 | P0/P1 | L | WP-01 |
| WP-10 | LAN Companion 安全与可测试重构 | P1 | L | WP-08 |
| WP-11A | 插件隔离 ADR 与迁移设计 | P0 | M | WP-02、WP-07、WP-08 |
| WP-11B | 插件运行时与数据隔离实施 | P0 | XL | WP-11A 获批、WP-08 |
| WP-12 | 遥控器与阅读器 UX 收尾（可选） | P2 | M | WP-04、WP-05、WP-09 |
| WP-13 | 文档、测试目标与 CI 集成 | P1 | M | 纳入本次发布的任务 |
| WP-14 | 全量验证与真机性能验收 | P0 | L | WP-13 |

---

## WP-01：JS 数值与递归边界安全

**优先级：P0｜规模：M｜依赖：无｜可与 Wave 1 所有任务并行**

### 目标
消除插件通过超大数、非有限数、循环对象和过深对象图导致的 Swift trap、栈溢出或无界处理，同时保持有效插件返回值不变。

### Write scope
- `Sources/VeneraCore/JSBridge/ArrayBufferBridge.swift`
- `Sources/VeneraCore/JSBridge/SendMessageBridge.swift`
- `Sources/VeneraCore/JSBridge/JSNumericConversion.swift`（可新建）
- `Sources/VeneraCore/Sources/ComicSourceParser.swift`
- `Tests/VeneraCoreTests/JSBoundarySafetyTests.swift`（新建）

不得修改 `JSEngine.swift`、`ImageManipulationBridge.swift`。

### 实施步骤
1. 阅读 `SendableJSON` 编解码和 `init.js` 调用方式，列出全部非安全整数转换。
2. 新增内部统一数值转换助手：
   - 使用 `Int(exactly:)` 或等价严格检查。
   - 处理 `NaN`、无穷、负值、±2⁶³ 附近、1e300。
   - delay 设置合理上下限，0 delay 归一到安全下限，避免零延迟自激。
3. `toSendableJSON` 增加对象身份检测、最大深度和总节点预算。
   - 循环或超限时给出可诊断结果/错误，不得递归到栈溢出。
   - 区分“当前递归栈”与“全局已访问”，不要把普通共享子对象误判为循环。
4. 二进制数组转换不得经过可能 trap 的 `Int(Double)`。
5. 保持普通字符串、布尔、日期、ArrayBuffer、Map 和普通 JSON 的现有行为。
6. 添加回归测试并运行现有 `JSBridgeContractTests`。

### 必测用例
- `randomInt`：正常、反向、超大范围、NaN、无穷。
- delay：0、负数、1ms、正常值、1e20、NaN。
- `intValue`：小数、字符串整数、±2⁶³ 附近、1e300。
- JSON：自引用、互相引用、重复但不循环的子对象、深度和节点超限。
- 字节数组：负数、256、1e300、合法 Uint8 范围。

### 验收标准
- [ ] 上述输入均无进程 trap、栈溢出或永久等待。
- [ ] 正常 JS Bridge 合约测试保持通过。
- [ ] 安全失败有明确、可测试的错误语义。
- [ ] 未修改 WP-07/WP-08 负责的文件。

---

## WP-02：Cookie 规范与写入范围

**优先级：P0/P1｜规模：M｜依赖：无｜可并行**

### Write scope
- `Sources/VeneraCore/Services/CookieStore.swift`
- `Sources/VeneraCore/Models/AccountModels.swift`（仅当必须为 `StoredCookie` 增加 `hostOnly`）
- `Tests/VeneraCoreTests/CookieStoreScopeTests.swift`（新建）

不得修改 `SendMessageBridge.swift`；域写入校验应在 `CookieStore.setCookies` 内完成。

### 实施步骤
1. 按 RFC 6265 语义区分 host-only 与 Domain Cookie。
2. 路径匹配必须满足：完全相同，或前缀匹配且下一字符为 `/`，或 Cookie path 本身以 `/` 结尾。
3. `setCookies` 校验 incoming domain 与 fallback URL host 的关系，拒绝无关域。
4. 拒绝明显公共后缀，例如 `com`；不得用“包含一个点即安全”冒充完整 PSL。
   - 可注入 suffix validator，保留后续换完整 PSL 的余地。
   - localhost 与 IP 地址单独处理。
5. 如扩展 `StoredCookie`，为旧 JSON 提供兼容解码和明确迁移语义。
6. 保持 Secure、HttpOnly、expires/max-age 的既有正确行为。

### 必测用例
| 场景 | 预期 |
|---|---|
| host-only `example.com` 请求 `example.com` | 发送 |
| host-only `example.com` 请求 `sub.example.com` | 不发送 |
| Domain `.example.com` 请求子域 | 发送 |
| path `/foo` 请求 `/foo`、`/foo/`、`/foo/bar` | 发送 |
| path `/foo` 请求 `/foobar` | 不发送 |
| 给 unrelated.example 写入当前 host 的 Cookie | 拒绝 |
| Domain `com` | 拒绝 |
| 旧版 cookies.json | 可读且迁移规则有测试 |

### 验收标准
- [ ] domain/path 矩阵全部通过。
- [ ] 插件不能借 `setCookies` 向无关域注入 Cookie。
- [ ] 旧数据不会静默丢失；迁移策略写入交付报告。
- [ ] WP-11A 能复用这里的接口和测试。

---

## WP-03：ViewModel 请求代际与乱序保护

**优先级：P1｜规模：M｜依赖：无｜可并行**

### Write scope
- `Sources/VeneraCore/ViewModels/DiscoverViewModel.swift`
- `Sources/VeneraCore/ViewModels/SearchViewModel.swift`
- `Sources/VeneraCore/ViewModels/CommentsViewModel.swift`
- `Tests/VeneraCoreTests/ViewModelGenerationTests.swift`（新建）

### 实施步骤
1. 参考 `BookshelfViewModel` 的 generation/source/folder 校验方式，不另建复杂框架。
2. Discover：源、探索页、分类变化使旧代际失效；所有加载在 await 后校验代际和上下文。
3. Search：为 drilldown reload/loadMore 增加代际保护，旧请求不得改变结果、分页 token 或 loading。
4. Comments：防止 `loadInitial` 重入以及 loadMore 与 reset 交错；发送后优先局部插入或安全刷新。
5. loading 只由当前代际请求修改。
6. 用可控延迟 mock transport 构造确定性乱序，不依赖长 sleep 猜测时序。

### 验收场景
- [ ] A 源请求发出后切到 B，A 后返回，页面仍只显示 B。
- [ ] 分类/筛选连续变化，旧结果不能追加到新结果。
- [ ] 前一代际请求完成不会把后一代际 `isLoading` 设为 false。
- [ ] 评论 initial 与下一页交错不会缺页、重复页或产生错误 next token。
- [ ] 既有正向搜索/分类测试保持通过。

---

## WP-04：阅读器退出、图片与异步视图生命周期

**优先级：P1｜规模：M｜依赖：无｜可并行**

### Write scope
- `Sources/VeneraTVApp/App/RootTabView.swift`
- `Sources/VeneraTVApp/Views/Reader/OnlineReaderView.swift`
- `Sources/VeneraTVApp/Components/AsyncCachedImage.swift`
- `Sources/VeneraCore/ViewModels/ReaderViewModel.swift`（仅退出清理幂等、进度刷新所需）
- `Tests/VeneraCoreTests/ReaderLifecycleWP04Tests.swift`（新建）

不得修改 `TVReaderHardwareViews.swift`，该文件归 WP-09。

### 实施步骤
1. 退出顺序改为：`await cleanupOnDisappear/flushProgress` → dismiss → reload history → `onDismiss`。
2. 保证 `onDisappear` 二次清理幂等，不重复写无效进度或取消无关任务。
3. 页面切换时按页面 identity 分离图片状态，或在新加载开始前清空旧位图。
4. 新页解码失败时显示失败占位，不得继续显示上一页。
5. `AsyncCachedImage` 在 URL/尺寸变化时清理旧图；取消与失败路径正确复位 `isLoading`。
6. 为 flush/重复 cleanup 添加测试，纯 SwiftUI 表现列入真机验收。

### 验收标准
- [ ] 阅读到新页后立即退出，历史列表和详情回调取得新章节/页码。
- [ ] 连续快速进入/退出不会重复刷新或出现旧进度回写。
- [ ] 新页加载中、失败、取消均不会无限保留旧页图或错误 spinner。
- [ ] WP-09 的硬件视图接口无需变化。

---

## WP-05：分类与焦点状态稳定性

**优先级：P1｜规模：M｜依赖：无｜可并行**

### Write scope
- `Sources/VeneraTVApp/Views/Discover/CategoryBrowseView.swift`
- `Sources/VeneraTVApp/Views/Settings/SettingsView.swift`
- `Sources/VeneraTVApp/Views/Detail/ComicDetailView.swift`
- `Sources/VeneraCore/ViewModels/CategoryRandomSelection.swift`（可新建纯逻辑）
- `Tests/VeneraCoreTests/CategoryRandomSelectionTests.swift`（新建）

不得修改 `DiscoverViewModel.swift`，避免与 WP-03 冲突。

### 实施步骤
1. 随机项按 `(sourceKey, partIndex, refreshToken, inputItemsIdentity)` 缓存。
2. 同一组输入下，section、orderedRows、preferredItem 必须读取同一份结果。
3. 只有“换一批”递增 refreshToken；动态分类真正变化时才更新输入快照。
4. 设置页源选择在 Button action 与焦点移动（`focusedItem` 变化）时同步切换编辑对象；`listResetRow` 始终保留占位，避免行集合变化冲击焦点。
5. 合并详情页重复默认焦点设置，避免延迟任务覆盖用户后续方向输入。
6. 纯随机选择逻辑放 Core 测试；焦点路径保留 tvOS 手测清单。

### 验收标准
- [ ] 普通重绘和焦点移动不改变随机项顺序或成员。
- [ ] 点击“换一批”只变化一次，preferred focus item 始终属于渲染集合。
- [ ] 设置页移动焦点会自动切换到该源对应的标签选项；点击/确认仍可切换，行集合保持稳定（`listResetRow` 恒显占位）。
- [ ] 详情页默认焦点不覆盖用户之后的操作。

---

## WP-06：设置页 I/O 与历史写入放大

**优先级：P1/P2｜规模：M｜依赖：无｜可并行**

### Write scope
- `Sources/VeneraCore/ViewModels/SettingsViewModel.swift`
- `Sources/VeneraCore/ViewModels/HistoryViewModel.swift`
- `Sources/VeneraCore/Services/HistoryStore.swift`
- `Tests/VeneraCoreTests/StoragePerformanceWP06Tests.swift`（新建）

不得修改 `ComicSourceManager` 或 descriptor。

### 实施步骤
1. `updateSources` 不再同步逐个读取脚本：捕获 descriptor 快照，后台计算，回 MainActor 应用。
2. 加 generation，防止旧源列表计算覆盖新列表；计算期间使用安全默认字段。
3. `supportedListDisplayFields` 不得在 View body 中同步读文件。
4. `HistoryStore` 增加批量元数据更新接口，变化合并后一次 `persist`。
5. `refreshAllMetadata` 改有限并发网络加载，聚合后批量写，保持进度和已读章节。
6. 保留退出时进度 flush 的可靠性。
7. 添加计数 backend，断言写入次数而非只测最终 JSON。

### 验收标准
- [ ] `updateSources` 同步调用路径无文件读取。
- [ ] 旧字段计算不会覆盖新源列表。
- [ ] N 条历史元数据刷新最多一次持久化写入（无变化时可为零次）。
- [ ] 批量更新不丢失阅读进度或 `readEpisodes`。
- [ ] 现有历史/设置测试保持通过。

---

## WP-07：JS 取消、Promise 与 loading 生命周期

**优先级：P0/P1｜规模：L｜依赖：WP-01｜与 WP-08 可并行**

### Write scope
- `Sources/VeneraCore/JSBridge/JSEngine.swift`
- `Sources/VeneraCore/JSBridge/SendMessageBridge.swift`（基于 WP-01 结果）
- `Sources/VeneraCore/Services/AggregatedSearchService.swift`
- `Sources/VeneraCore/ViewModels/AppViewModel.swift`（仅 loading ID/回调生命周期）
- `Tests/VeneraCoreTests/JSEngineCancellationTests.swift`（新建）
- `Tests/VeneraCoreTests/AggregatedSearchCancellationTests.swift`（新建）
- `Tests/VeneraCoreTests/JSLoadingLifecycleTests.swift`（新建）

不得修改 WP-03 负责的页面 ViewModel。

### 实施步骤
1. 盘点 `evaluate`、`evaluateCompute`、`invokeImageOnResponse`、`invokeImageOnLoadFailed` 的所有 continuation 出口。
2. 用统一操作记录管理取消：接入 `withTaskCancellationHandler`；完成后清理 registry； continuation 只 resume 一次；区分等待方取消和底层下载取消。
3. 永不 settle 的 Promise 必须可随取消/超时结束，正常慢请求不得被误取消。
4. HTTP 独立 Task 可追踪，Promise settle 后清理。
5. 聚合搜索取消时调用 `group.cancelAll()`，子任务在 await 前后检查取消。
6. `init.js` 缓存到 Engine，仅 reset 或配置变化时重新读盘。
7. `showLoading/cancelLoading` 建立 loadingID ↔ callbackID 映射；AppViewModel 使用活跃 ID 集合。
8. 取消与正常结束都释放不再需要的 JS callback。
9. `reset()` 若保留公共能力，补并发/旧 context 回调测试；否则明确限制使用。

### 必测场景
- HTTP 未完成时取消调用方。
- `new Promise(() => {})` 后取消。
- resolve/reject 与 cancel 竞争，continuation 不重复 resume。
- 搜索取消后全部子任务结束，新搜索不被旧代际阻塞。
- 重复 cancelLoading、漏 cancel、正常结束后的 callback 数量。
- 连续调用不再每次读取 `init.js`；reset 后仍正确加载。

### 验收标准
- [ ] 所有异步入口具备完成、失败、取消三条路径。
- [ ] 无 checked continuation 泄漏、死锁或 JS 跨队列访问。
- [ ] 搜索和 loading 计数在异常路径后恢复。
- [ ] 测试使用可控 Promise/continuation，而非长时间 sleep。

---

## WP-08：网络、图片像素与缓存资源上限

**优先级：P0/P1｜规模：L｜依赖：WP-01｜与 WP-07 可并行**

### Write scope
- `Sources/VeneraCore/Services/NetworkClient.swift`
- `Sources/VeneraCore/Services/ImageCacheService.swift`
- `Sources/VeneraCore/JSBridge/ImageManipulationBridge.swift`
- `Tests/VeneraCoreTests/NetworkResourceLimitTests.swift`（新建）
- `Tests/VeneraCoreTests/ImageResourceSafetyTests.swift`（新建）
- `Tests/VeneraCoreTests/ImageCacheCancellationTests.swift`（新建）

### 实施步骤
1. NetworkClient 增加可配置响应字节上限：同时检查 Content-Length 与实际读取字节；为普通 JS 请求、图片、LAN 下载提供不同配置；默认值记录理由。
2. 需要完整 Data 的 JS Hook 无法完全流式化时，也必须先限制下载大小；不得虚假声称“已全面流式化”。
3. PixelImageBuffer：所有尺寸乘法使用溢出检查和像素预算；解码前读取属性；copy/rotate/fill 同样检查溢出。
4. 限制 `modifyImage` 并发，避免多个 VM + 全尺寸 RGBA 同时驻留。
5. 非法 `modifyImage` 返回对象/key 显式报错，不再把 key 0 当成功；仅在需要时输出 PNG。
6. 移除 `appVersion = "1.6.0"` 的独立硬编码，复用运行环境配置。
7. ImageCache 去重：先测清 Task.value 和取消语义；条目清理与底层下载完成绑定；明确等待者与共享下载取消的所有权策略。
8. 评测后再决定是否引入临时文件/mmap；不要同时重写存储格式和网络协议。

### 验收标准
- [ ] 超大 Content-Length、无 Content-Length 超限响应均被中止。
- [ ] 超大图片、乘法溢出、解压炸弹样例返回错误而非 trap/OOM。
- [ ] 非法 `modifyImage` 返回值不会静默输出原图 PNG。
- [ ] 同 key 并发只有一个底层下载；等待者返回不会提前移除仍在运行的登记。
- [ ] 取消后缓存写与不写的行为与测试、注释一致。
- [ ] 现有缓存容量/清理测试保持通过。

---

## WP-09：条漫窗口和布局性能

**优先级：P1｜规模：L｜依赖：无，最终与 WP-04 集成｜可与 Wave 1 并行**

### Write scope
- `Sources/VeneraTVApp/Views/Reader/TVReaderHardwareViews.swift`
- `Sources/VeneraCore/ViewModels/ReaderWindowPolicy.swift`（可新建纯逻辑）
- `Tests/VeneraCoreTests/ReaderWindowPolicyTests.swift`（新建）

不得修改 `OnlineReaderView.swift` 或 `ReaderViewModel.swift`；保持 representable 接口。

### 实施步骤
1. 把可见、预取、保留窗口计算提取为纯逻辑并先补测试。
2. 短期优化：宽度/比例未变时不全量重算高度；`syncSlotStates` 不处理远离窗口的 slot。
3. 实施窗口化 slot：可见区域 ±N 创建真实图片 View，窗口外仅保留轻量占位，或改用 `UICollectionView` 复用；只选一种方案。
4. 保存逻辑页码，不以 UIKit cell index 代替漫画页码。
5. 比例异步到达时只更新必要占位，防止整章跳动。
6. 保持 WP-04 的生命周期修复，本任务不改动遥控器按键语义（阅读器手势由 WP-12 定义）。

### 必测场景
- 0/1 页、窗口边界、首尾页、200/500 页章节。
- 跳转中部、快速拖动、改变列宽、切换章节、比例后到达。
- 失败页重试、加载占位、窗口回收与重建。

### 验收标准
- [ ] 实际图片 View 数量由窗口大小决定，而非章节总页数。
- [ ] 常规滚动不执行全章节 `layoutSubviews/syncSlotStates`。
- [ ] 跳转后页码、阅读进度和位置正确。
- [ ] 提供 Instruments 前后对比；若环境不支持，列为真机待验收，不虚构提升数字。

---

## WP-10：LAN Companion 安全与可测试重构

**优先级：P1｜规模：L｜依赖：WP-08**

### Write scope
- `Sources/VeneraCore/Services/LANCompanionServer.swift`
- `Sources/VeneraCore/Services/LANCompanionHTTPParser.swift`（可新建 internal）
- `Sources/VeneraCore/Services/LANCompanionPageRenderer.swift`（可新建 internal）
- `Tests/VeneraCoreTests/LANCompanionHTTPSecurityTests.swift`（新建）
- `Tests/VeneraCoreTests/LANCompanionRequestTests.swift`（新建）

不得修改 `NetworkClient.swift`；使用 WP-08 提供的限制接口。

### 实施步骤
1. 保持 `start/stop/eventStream/handleHTTPRequest` 外部行为稳定，将解析与 HTML 渲染拆为内部模块，不制造多层转发接口。
2. 增加最大连接数、空闲读取超时和会话 TTL；stop 时取消全部连接和请求 Task。
3. 请求大小按用途配置，源 JS/索引采用 WP-08 的实际下载限制。
4. chunked 要么正确解码，要么明确返回 411/501；不得把 body 当空包后返回误导性 JSON 错误。
5. 重复/冲突 Content-Length 必须拒绝；header/body 解析保持线性复杂度。
6. token 比较、过期和会话失效有测试；Host/Origin 校验不得破坏手机局域网访问。
7. 拉取源只允许 http/https。是否阻挡私网/回环地址列为产品兼容决策，不得擅自导致本地源无法安装。
8. 保持 HTML 转义、Cookie/localStorage 导入和普通手机浏览器表单流程。

### 必测场景
- 无 token、错误 token、过期 token、stop 后请求。
- 正常/重复 Content-Length、chunked、header 不完整、8MiB 边界。
- 连接数上限、慢连接超时、客户端断开后请求取消。
- 源下载超限、非 HTTP scheme、会话停止后的回调。
- 恶意源名称不形成 HTML 注入。

### 验收标准
- [ ] 主要解析逻辑无需真实 socket 即可测试。
- [ ] 正常手机上传 Cookie 和 JS 的兼容流程有测试或手测证据。
- [ ] 文档披露明文 HTTP/局域网信任限制，不把 token 描述成 TLS 替代品。

---

## WP-11A：插件隔离 ADR 与迁移设计（设计关口，不写生产代码）

**优先级：P0｜规模：M｜依赖：WP-02、WP-07、WP-08｜只交付设计**

### Write scope
- `docs/adr/0001-plugin-runtime-isolation.md`（新建）
- `docs/PLUGIN_ISOLATION_MIGRATION.md`（新建；因 D-002 选择“不迁移、用户重登”，该迁移设计稿已废止删除）

不得修改任何 `Sources/`、`Tests/`。

### ADR 必须回答
1. 插件是完全可信、半可信还是不可信？对应安全承诺是什么？
2. 是否采用每源独立 `JSVirtualMachine + JSContext + serial queue`？为何？
3. `ComicSourceParser` 如何保留外观接口并路由到每源 runtime，避免修改全部 ViewModel？
4. Runtime 的创建、并发、删除、重载、异常重置及 in-flight lease 如何管理？
5. Bridge 如何在 Swift 侧绑定可信 sourceKey？
6. Cookie 是每源独立 jar，还是显式域授权的共享 jar？CDN/多域登录如何兼容？
7. 旧源数据文件、密码、Cookie、localStorage 如何迁移和回滚？
8. 每源上下文内存预算、冷启动代价、最大活跃 runtime 数及淘汰策略是什么？
9. 如何复用 WP-07 的取消模型，避免两套取消体系？
10. 分阶段交付及回滚策略是什么？

### 必须包含的对抗性测试设计
- A 读取/写入 B 的 data、settings、account。
- A 读取 B 域 Cookie、修改共享 Network 全局函数、覆盖 `ComicSource.sources`。
- 删除/重载源时旧 Promise 后返回，不能写入新 runtime。
- A 的零延迟 timer/慢请求不阻塞 B 的 JS 求值。
- 多源聚合搜索的内存与并发不超过批准预算。

### 获批条件
- [ ] 产品负责人明确信任模型和旧数据迁移选择。
- [ ] 技术负责人确认接口、内存预算、分阶段步骤和回滚方案。
- [ ] WP-11B 的最终 Write scope 根据 ADR 填实后才能开始。

---

## WP-11B：插件运行时与数据隔离实施

**优先级：P0｜规模：XL｜依赖：WP-11A 获批、WP-08｜不得提前开始**

> 准确文件范围必须复制获批 ADR。不得借“隔离”改变插件公开协议或产品边界。

### 默认 Write scope（最终由 ADR 确认）
- `Sources/VeneraCore/Sources/ComicSourceManager.swift`
- `Sources/VeneraCore/Sources/ComicSourceParser.swift`
- `Sources/VeneraCore/Sources/PluginRuntime.swift`（可按 ADR 新建）
- `Sources/VeneraCore/Sources/FileSourceDataPersistence.swift`
- `Sources/VeneraCore/JSBridge/JSBridgeProtocols.swift`
- `Sources/VeneraCore/JSBridge/JSEngine.swift`
- `Sources/VeneraCore/JSBridge/SendMessageBridge.swift`
- `Sources/VeneraCore/Services/CookieStore.swift`
- `Tests/VeneraCoreTests/PluginIsolationTests.swift`（新建）
- `Tests/VeneraCoreTests/PluginRuntimeLifecycleTests.swift`（新建）

### 最低实施要求
1. 保留 `ComicSourceParser` 对 ViewModel 的现有外观接口，内部按 sourceKey 路由。
2. JS 消息中的 key 不再被当作授权凭据；Bridge 从原生 runtime 上下文取得 sourceKey。
3. 跨源 load/save/delete/load_setting 和 Cookie 访问失败并给出可诊断错误。
4. 插件不能通过共享全局对象拦截其他插件的网络和回调。
5. 删除、重载和 reset 对 in-flight 操作有明确 lease/取消语义，不使用已销毁 context。
6. 迁移失败保留旧数据，不静默重置登录态或设置。
7. 运行 WP-11A 的对抗性测试及现有搜索、账号、收藏、阅读器 Hook 测试。
8. 提供启动时间、runtime 数量和稳态内存对比；不支持则标 NOT_RUN。

### 验收标准
- [ ] 跨源攻击测试被拒绝，合法跨域请求按 ADR 工作。
- [ ] ViewModel 无需知道每源 context 的存在。
- [ ] 一个源的慢 JS 不造成所有源共享队列头阻塞；同步死循环若仍无法解决，明确剩余限制。
- [ ] 不出现清理一个源却删除全部源数据的回归。

---

## WP-12：遥控器与阅读器 UX 收尾（可选）

**优先级：P2｜规模：M｜依赖：WP-04、WP-05、WP-09**

### Write scope
- `Sources/VeneraTVApp/Views/Reader/TVReaderHardwareViews.swift`
- `Sources/VeneraTVApp/Views/Reader/OnlineReaderView.swift`
- `Sources/VeneraTVApp/Components/TVFocusStyles.swift`（仅稳定焦点 ID 必需）
- `Tests/VeneraCoreTests/ReaderInteractionPolicyTests.swift`（可新建纯逻辑）

### 已确认的产品选择（2026-12-25，记录见 `docs/change-requests/PR-16.md`）
- **单击立即翻页；放大/还原改由长按 select（0.5s）触发**，不再保留延迟双击区分与按键等待提示圆环。
- 原「延迟单击 + 双击缩放」方案已废弃，不再作为验收依据。
- 放大态下单次 select 为无动作（避免缩放时误翻页）；失败页单击改为重试该页。

### 范围
- 解除快速翻页与缩放冲突：单击立即翻页，长按 select 缩放；失败页单击改为重试该页；放大态单击不翻页。
- HUD 焦点 ID 使用稳定语义 ID，不因章评按钮出现而改变已有 ID。
- 页面比例双页重排若需修改，先记录产品预期并更新现有测试。
- 失败页提供显式重试入口。
- 关闭圆环手势时一并关闭时间线预览、取消进行中的预览，并隐藏预览开关直至重新开启圆环（`ReaderJogWheelPreferences` 统一持久化级联）。
- 滚轮调节态每次完整滑动手势最多调整 1 档；HUD 在分页模式显示「翻页方向：」，设置页 `listResetRow` 恒显占位。
- 时间线预览横向拖动只跟随翻页方向，不受 `scrollDirection` 影响。
- 最后一页隐藏下一页滑动箭头；双页模式允许 `pagedDirection` 独立覆盖翻页手势方向（页码顺序仍按版面 RTL/LTR 显示）。
- 跨 WP 文件授权与集成修复说明见 `docs/change-requests/PR-16.md`。

### 验收标准
- [ ] 快速连续翻页不会意外缩放。
- [ ] details 异步到达不会让当前 HUD 焦点失效。
- [ ] 失败页停留时可直接重试。
- [ ] 最后一页不显示下一页滑动箭头。
- [ ] 关闭圆环手势后预览开关关闭且进行中的预览被取消。
- [ ] Siri Remote 相关项列出真机验收步骤。

---

## WP-13：文档、测试目标与 CI 集成

**优先级：P1｜规模：M｜依赖：除可选 WP-12 外，所有纳入本次发布的任务**

### Write scope
- `Package.swift`
- `project.yml`
- `.github/workflows/build-tvos.yml`
- `README.md`
- `docs/ARCHITECTURE.md`
- `docs/SOURCE_COMPATIBILITY.md`
- `docs/TESTING.md`（新建）
- `Tests/VeneraTVAppTests/`（仅新增 scaffolding，不改生产代码）

### 实施步骤
1. 根据最终实现更新架构图、插件运行时、取消模型、LAN 安全限制和存储路径说明。
2. 删除“无代理设置”等过期描述，核实后更新文件/测试概览。
3. 将可独立测试的 UI/阅读器逻辑接入合适目标；App scheme 不再固定 `testTargets: []`。
4. CI 至少保留 macOS `swift test`、tvOS 未签名 Release build，以及可行的 tvOS Simulator 测试 job。
5. 测试不依赖公网，PR 与 main 使用相同必要检查。
6. 许可证由仓库所有者选择，执行模型不得擅自添加。
7. 汇总跨任务接口变化、迁移和回滚说明。

### 验收标准
- [ ] 文档与代码一致，无已知矛盾。
- [ ] 干净 checkout 后生成项目、测试和构建通过。
- [ ] 测试日志（本地或 CI 均可）显示测试实际执行，而非只有编译。
- [ ] 所有 NOT_RUN 项在发布清单中可见。

---

## WP-14：全量验证与真机性能验收（集成负责人）

**优先级：P0｜依赖：WP-13**

### 功能回归
- [ ] 源导入、启停、排序、删除与重载。
- [ ] 密码、Cookie、WebView/localStorage 登录和自动 reLogin。
- [ ] 探索、分类、随机换一批、排行、聚合搜索、单源分页。
- [ ] 收藏文件夹、评论、点赞、标签跳转。
- [ ] LTR、RTL、双页、Webtoon、缩放、章节跳转、历史恢复。
- [ ] LAN 手机上传；断网、超时、会话过期。

### 对抗性与资源回归
- [ ] 所有新增安全、取消、竞态测试执行。
- [ ] 200–500 页章节快速滚动，无错误页码或视图无限增长。
- [ ] 4K/超长图、比例后到达、解码失败和内存警告。
- [ ] 快速切源、改筛选、反复进出阅读器，无旧内容覆盖。
- [ ] 前后台、Wi-Fi 改变、LAN sheet/JS dialog 叠层，无永久 loading 或焦点锁死。
- [ ] Instruments 记录启动、峰值内存、CPU、解码和磁盘写入前后数据。

### 发布门槛
1. P0/P1 测试无失败，无已知崩溃型输入未处理。
2. Swift 6 strict concurrency 和 tvOS Release build 通过。
3. WP-11B 未完成时，发布说明必须保留“仅安装可信插件”提示。
4. 真机未验证项由发布负责人逐项接受，不得由执行模型默认视为通过。

---

## 15. 集成负责人的合并顺序

1. 确认 Wave 1 各分支只修改自己的 Write scope。
2. 按 WP-01 → WP-02/WP-03/WP-04/WP-05/WP-06/WP-09 合并并跑 Core 测试。
3. 合并 WP-07、WP-08，重点复查 `SendMessageBridge` 与 WP-01 的叠加差异。
4. 合并 WP-10，执行 LAN 全套测试。
5. WP-11A 仅合并 ADR；未获批不得合并 WP-11B。
6. WP-11B 单独作为大型迁移验收，不与 UX 改动混在同一提交。
7. 可选合并 WP-12。
8. 最后 WP-13，重建 Xcode 项目，执行 WP-14。

每个合并点至少运行：

```bash
git diff --check
swift test
```

冲突涉及两个任务的核心逻辑时，退回对应执行模型修复，不机械选择 ours/theirs。

---

## 16. 每个执行模型的交付模板

```markdown
## <WP-XX> 交付

### 结果
- 状态：DONE / PARTIAL / BLOCKED
- 基准与分支：
- 提交哈希：

### 实现摘要
-

### 文件变更
- <path>：<说明>

### 测试
- <精确命令>：PASS / FAIL / NOT_RUN
- 新增测试场景：
- 未运行原因（若有）：

### 接口与数据迁移
- 公共接口变化：无 / 有
- 旧数据兼容与回滚：

### 范围确认
- 仅修改 Write scope：是 / 否
- git diff --check：PASS / FAIL

### 剩余风险与集成注意事项
-
```

### BLOCKED 时的最低信息
1. 具体阻塞条件及已尝试的 2–3 条路径；
2. 相关文件、错误日志和最小复现；
3. 需要谁提供什么决定或接口；
4. 已修改文件列表及是否可安全部分合并。

---

## 17. 明确不在本轮范围

- 离线下载、WebDAV 同步。
- 全仓依赖升级、UI 主题重设计、SwiftUI/UIKit 全面互改。
- 无 ADR 的插件协议重写。
- 为追求“流式化”而破坏需要完整 ArrayBuffer 的插件 Hook。
- 未经所有者选择直接新增许可证。
- 以静态推理代替 tvOS 真机性能验收。

完成标准不是每个模型都提交代码，而是：**每项变更能独立审查、可验证、可回滚，并在集成后不破坏现有插件与 TV 阅读体验。**
