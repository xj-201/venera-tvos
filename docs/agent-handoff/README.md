# Venera tvOS Agent 任务交接总控

## 1. 使用方式

1. 外部实现 agent：领取对应任务卡和 [COORDINATION.md](COORDINATION.md)，不要仅凭标题执行。
2. `venera` 轻任务组：按第 2 节批次领取 WP-01～WP-06，重任务不得绕过前置依赖直接实现。
3. 集成负责人：按第 3～4 节顺序创建 worktree、分发、只读复审并合入。
4. 每个任务的交付报告写到工作区根目录 `agent-reports/<任务号>.md`。
5. 所有文档都是计划/交接材料，不代表生产修改已完成。
6. WP-07A～WP-10C 任务卡已完成并归档至 `docs/archive/`；CI Runner 协议文档已随自托管 Runner 方案停用而删除。

## 2. 轻任务实际路由分配

正式路由：`provider=magpie`、`model=group/venera`。不指定 `reasoning_effort`，使用组默认策略。

| 批次 | 工作包 | 工作说明 | 代码输出目录 | 独立测试输出 |
|---|---|---|---|---|
| Batch 1 | WP-01 | JS 数值与递归边界安全 | `Sources/VeneraCore/JSBridge/`、`Sources/VeneraCore/Sources/ComicSourceParser.swift` | `Tests/VeneraCoreTests/JSBoundarySafetyTests.swift` |
| Batch 1 | WP-02 | Cookie domain/path 与写入范围 | `Sources/VeneraCore/Services/CookieStore.swift`、必要时 `Models/AccountModels.swift` | `Tests/VeneraCoreTests/CookieStoreScopeTests.swift` |
| Batch 1 | WP-03 | Discover/Search/Comments 代际保护 | `Sources/VeneraCore/ViewModels/` | `Tests/VeneraCoreTests/ViewModelGenerationTests.swift` |
| Batch 2 | WP-04 | 阅读器退出与图片生命周期 | `Sources/VeneraTVApp/App/RootTabView.swift`、`Views/Reader/OnlineReaderView.swift`、`Components/AsyncCachedImage.swift`、必要的 ReaderVM | `Tests/VeneraCoreTests/ReaderLifecycleWP04Tests.swift` |
| Batch 2 | WP-05 | 随机分类与焦点稳定性 | `Sources/VeneraTVApp/Views/Discover/CategoryBrowseView.swift`、`Views/Settings/SettingsView.swift`、`Views/Detail/ComicDetailView.swift`、新随机选择逻辑 | `Tests/VeneraCoreTests/CategoryRandomSelectionTests.swift` |
| Batch 2 | WP-06 | 设置后台 I/O 与历史批量写 | `Sources/VeneraCore/ViewModels/SettingsViewModel.swift`、`HistoryViewModel.swift`、`Services/HistoryStore.swift` | `Tests/VeneraCoreTests/StoragePerformanceWP06Tests.swift` |

每个轻任务的 complete Read/Write scope 仍以 [MODIFICATION_PLAN.md](../MODIFICATION_PLAN.md) 对应 WP 任务卡为准。子 agent 的报告分别为 `agent-reports/WP-01.md`～`WP-06.md`。

**路由门槛**：`magpie/group/venera` 当前 Session 曾返回 not allowed。执行负责人必须重新验证授权后才能启动；禁用状态不得替换为其他 Provider，也不得把准备任务写成已分发。

## 3. 重任务交接卡

| ID | 内容 | 前置依赖 | 文档 |
|---|---|---|---|
| WP-07A | JS Engine 取消核心与操作注册表 | WP-01 已合入集成分支；现有 JSBridgeContractTests 的正常契约为兼容基线 | [任务卡（已归档）](../archive/WP-07A-engine-cancellation-core.md) |
| WP-07B | Bridge、聚合搜索与 Loading 生命周期 | WP-07A 已合入，取消接口和 reset 限制已冻结 | [任务卡（已归档）](../archive/WP-07B-bridge-search-loading.md) |
| WP-08A | NetworkClient 响应资源上限 | WP-01 已合入，正常网络兼容行为有基线 | [任务卡（已归档）](../archive/WP-08A-network-response-limits.md) |
| WP-08B | PixelImageBuffer 与 ModifyImage 安全 | WP-01 已合入；不依赖 WP-08A 的网络实现 | [任务卡（已归档）](../archive/WP-08B-image-manipulation-safety.md) |
| WP-08C | ImageCache 下载登记与缓存生命周期 | WP-01 已合入；WP-08A 可并行，本任务不得依赖其新接口 | [任务卡（已归档）](../archive/WP-08C-image-cache-lifecycle.md) |
| WP-09A | 条漫窗口策略与布局短期优化 | 无代码依赖；与 WP-04 的文件范围保持分离 | [任务卡（已归档）](../archive/WP-09A-window-policy-layout.md) |
| WP-09B | Webtoon Slot 窗口化/复用 | WP-09A 已合入，窗口策略及生命周期约定稳定 | [任务卡（已归档）](../archive/WP-09B-slot-virtualization.md) |
| WP-10A | LAN HTTP 解析器与页面渲染器提取 | 无强制代码依赖，但WP-10B 必须基于本任务结果 | [任务卡（已归档）](../archive/WP-10A-http-parser-renderer.md) |
| WP-10B | LAN 连接与会话生命周期 | WP-10A 已合入，HTTP parser/renderer 接口稳定 | [任务卡（已归档）](../archive/WP-10B-connection-session-lifecycle.md) |
| WP-10C | LAN 源与索引下载安全 | WP-08A 已合入并冻结接口；WP-10A、WP-10B 已合入 | [任务卡（已归档）](../archive/WP-10C-download-hardening.md) |
| WP-11B1 | 每源 Plugin Runtime Registry | WP-11A ADR 已获用户书面批准；WP-07 与 WP-08 已集成，runtime 内存和取消预算明确 | [任务卡](WP-11B1-runtime-registry.md) |
| WP-11B2 | Manager 与 Parser 按源路由 | WP-11B1 已合入，WP-11B1-INTERFACE.md 已冻结 | [任务卡](WP-11B2-manager-parser-routing.md) |
| WP-11B3 | 插件数据与 Cookie 隔离执行 | WP-11B2 已合入且生命周期路由测试通过；WP-02 Cookie 基础规则已合入 | [任务卡](WP-11B3-data-cookie-isolation.md) |

## 4. 执行顺序

```text
Wave 1：WP-01、WP-02、WP-03 →（补位）WP-04、WP-05、WP-06
           │
Wave 2A：WP-07A、WP-08A、WP-08B、WP-08C（write scope 分开，可并行）
           ├─ WP-07A → WP-07B
           └─ WP-08A ───────────────┐
Wave 2B：WP-09A → WP-09B            │
Wave 3： WP-10A → WP-10B → WP-10C ──┘
           │
Wave 4： WP-11A（ADR、人审）→ WP-11B1 → B2 → B3（B4 已随 D-002 废止）
           │
Wave 5： WP-13（集成负责人）→ WP-14（发布验收）
```

- WP-08A/B/C 的情况下游只能在对应接口合入后启动；不得把“正在审查”当成已合入。
- WP-09A 可提前做纯窗口策略，但 B 必须等待 A 的集成结果。
- WP-10C 同时依赖 WP-08A 和 WP-10A/B，三者缺一不可。
- WP-11B1～B3 **严格串行**（B4 迁移验证已随 D-002 废止），WP-11A 未获用户批准时整个 B 系列保持 blocked。
- WP-12 为可选 UX 工作，沿用总体计划，不阻塞 WP-13/14。

## 5. 文件与报告约定

- 生产代码：一律在任务卡 Write scope 指定路径。
- 测试代码：一律在 `Tests/VeneraCoreTests/` 的任务专属新文件，除非任务卡明确允许其他路径。
- 其他设计/验证文档：`docs/agent-handoff/` 或任务卡指定路径。
- 执行报告：工作区根目录 `agent-reports/`，不纳入生产包。
- worktree：工作区根目录 `agent-worktrees/<WP-ID>/`。
- 所有 worktree 必须基于对应前置依赖已合入后的最新集成分支。

## 6. 完成标准

- [ ] 任务卡列出的生产、测试、文档文件均真实存在。
- [ ] 单元测试、回归测试与真机验证分别记录精确状态；无伪造 PASS。
- [ ] 另一 agent 已完成只读复审，P0/P1 问题清零。
- [ ] 集成负责人已检查 diff、写范围、依赖和 `git diff --check`。
- [ ] 发布验收统一执行 [WP-14-RELEASE-CHECKLIST.md](WP-14-RELEASE-CHECKLIST.md)。
