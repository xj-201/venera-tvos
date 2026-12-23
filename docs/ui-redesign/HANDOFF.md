# 交接文档 · 左侧栏导航改造（2026-12-24）

## 一句话现状

顶部 TabBar 已替换为**左侧唤出侧栏**（无悬浮胶囊、仅 Menu/返回键唤出），代码已完成并通过模拟器编译，**唯一截图已拍但尚未人工查看交互细节**。未提交 git。

## 方向变化（本会话的关键转折）

1. **起点**：`docs/ui-redesign/PLAN.md` 是"左侧抽屉 + ☰ 图标"的方案，`draft-01/` 是可交互空壳原型。
2. **第一次转向**：用户要求"官方左侧栏效果，但不留悬浮胶囊"。查证结论：
   - tvOS 18 官方 `sidebarAdaptable` / `NavigationSplitView` 选中后**强制折叠成悬浮胶囊**，无公开 API 可关 → 要"无胶囊"只能自建。
   - 参考项目 `never88gone/thldytv` 只有截图无源码，且是"顶部胶囊导航"，不是侧栏，不构成参考。
3. **最终决定（用户拍板）**：自建侧栏，**只通过遥控器 Menu/返回键唤出**，并明确要求：
   - 不加任何 `☰` 图标 / 左缘把手 / 固定顶栏。
   - 页名胶囊：推荐页胶囊「推荐」、搜索页胶囊「聚合搜索」在搜索框左侧、书架页胶囊「书架」在收藏夹左侧、历史/设置胶囊即「历史」「设置」。
   - 改完不直接编译（后续用户主动要求模拟器验证）。

## 已完成的改动（9 个文件）

### 新增
| 文件 | 内容 |
|---|---|
| `Sources/VeneraTVApp/App/TVSidebarNavigator.swift` | `@Observable` 协调器：`isPresented`、`canPresent` 闭包（阻断覆盖层校验）、`present()`/`dismiss()`/`select(_:in:)`。选择标签只改 `selectedTab` 并关闭，**保留各标签导航栈**（与旧顶部栏行为一致） |
| `Sources/VeneraTVApp/App/TVSidebarView.swift` | `TVSidebarPanel`（520 宽、右侧两角 32、ultraThinMaterial + 黑 55% 叠加、右缘 1pt 描边、全屏 scrim、顶部品牌区、5 行标签、底部"返回键 关闭"）+ `TVSidebarRowButtonStyle` + `Color.veneraAccent`（#6EAFF，代码内定义，不依赖缺失的 AccentColor 资产） |

### 修改
| 文件 | 改动 |
|---|---|
| `App/RootTabView.swift` | 删除顶部 TabBar 及 `TVTabBarNavigator`/`TVTabBarItemButtonStyle`；改为内容 ZStack + 侧栏覆盖层（`.move(edge: .leading)` 动画）；内容区 `.focusScope(contentFocusScope)` + `.disabled(侧栏打开时)`；侧栏关闭后 `resetFocus(in:)` 恢复焦点（延迟一个 `Task.yield()` tick，防被禁用态吞掉）；`onAppear` 注入 `canPresent = { !hasBlockingGlobalOverlay }` |
| `Views/Discover/DiscoverView.swift` | 页面标题「推荐页」；源胶囊行首加「推荐」页名胶囊；`.onExitCommand` → `sidebarNavigator?.present()` |
| `Views/Search/AggregatedSearchView.swift` | 搜索框左侧「聚合搜索」胶囊，**仅根标签显示**（`if headerTitle == nil` 守卫，标签子页不出现）；排序弹层标题改「聚合搜索页漫画源排序」 |
| `Views/Bookshelf/SourceBookshelfView.swift` | 收藏夹胶囊左侧「书架」胶囊；两处 `.onExitCommand`（空态 + 详情面板）改唤出侧栏 |
| `Views/History/HistoryView.swift` | 头部行首「历史」胶囊；`.onExitCommand` 改唤出 |
| `Views/Settings/SettingsView.swift` | 侧栏顶部「设置」胶囊替换原 largeTitle；`.onExitCommand` 改唤出 |
| `Views/Settings/SourceManagementView.swift` | 能力标签「发现」→「推荐」 |

### 刻意未动
- `TVLayout.usableContentWidth = 1644`、网格列数算法、`VeneraCore`、各页焦点 ID 体系（`TVRowFocusItem`/`.focused`/`.tvRowFocusNavigation`）全部保持不变。
- 部署目标仍为 tvOS 17.0（`project.yml`）。

## 本轮修掉的两个真实 bug
1. `canPresent` 语义写反（会变成"有覆盖层才允许打开"）→ 已改为 `{ !hasBlockingGlobalOverlay }`。
2. 侧栏关闭与内容解禁同帧发生，`resetFocus` 被禁用态吞掉 → 延迟一个 tick + `guard !isPresented` 防重入。

## 模拟器验证进度
- ✅ `xcodegen generate` 成功
- ✅ `xcodebuild ... build` **BUILD SUCCEEDED**（`-derivedDataPath build/DerivedData`，destination `B276D59C-158F-454C-A19C-AB3C641F9476`）
- ✅ 已安装并启动（PID 62680）
- ⚠️ 已拍首屏截图 `docs/ui-redesign/sim/01-launch.png`（3840×2160），**但本模型无法直接查看图片内容**——需要人工确认首屏显示效果（推荐页标题、源胶囊、推荐胶囊、网格正常）。

## 待办（按优先级）
1. **人工看首屏截图** `docs/ui-redesign/sim/01-launch.png`：确认推荐页标题/胶囊/网格正常。
2. **交互验证（模拟器，需 Siri Remote 或 simctl 模拟按键）**：
   - Menu 打开侧栏 → 5 行（推荐/聚合搜索/书架/历史/设置）→ 选中切换；
   - 侧栏内 Menu 关闭，焦点是否回到内容区正确位置（`resetFocus` 会回到内容区默认焦点；若体验不佳需给各页首选入口补 `prefersDefaultFocus`）；
   - 已推入子页面时按 Menu 应逐层返回，**不应**误开侧栏（各页 `navPath.isEmpty` 守卫已保留，预期安全但未实测）；
   - LAN 助手/JS 对话框/错误弹窗/阅读器打开时按 Menu **不应**唤出侧栏（`canPresent` 守卫，预期安全但未实测）。
3. 其余页面截图（搜索/书架/历史/设置）+ 侧栏展开态截图。
4. 全部验证通过后 git commit（当前未提交，7 改 2 新）。

## 关键设计约束（给后续会话）
- 侧栏是**覆盖层**，不改变内容宽度；`TVLayout.usableContentWidth` 恒为 1644。
- 侧栏**只靠 Menu/返回键**唤出，无任何常驻可见入口（用户明确要求无胶囊、无 ☰）。
- 侧栏唤出职责在各根页面 `.onExitCommand`（保留 navPath 守卫），RootTabView 内容层不再挂 `onExitCommand`——否则子页面按 Menu 会误开侧栏。
- 强调色统一用 `Color.veneraAccent`（TVSidebarView.swift 顶部 extension），不要新增 `Color.accentColor`（项目无 AccentColor 资产，会回退系统蓝）。
- 页名胶囊均为**纯展示**（不可聚焦），用 `.accessibilityAddTraits(.isHeader)`。

## 环境备忘
- worktree：`/Users/maxiu/Documents/venera-tvos/.agents/worktrees/dsh-newui`
- 模拟器 UDID：`B276D59C-158F-454C-A19C-AB3C641F9476`（tvos-test-device，AppleTVSimulator26.2）
- 构建产物：`build/DerivedData/Build/Products/Debug-appletvsimulator/VeneraTV.app`
- 截图目录：`docs/ui-redesign/sim/`
- 注意：`~/Library/Caches/org.swift.swiftpm` 写入曾被沙箱拦截，需 `danger-full-access` 或重定向 HOME 才能解析包依赖。
