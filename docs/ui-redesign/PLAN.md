# Venera tvOS UI 重设计 · 空壳先行（无常驻顶栏、无标题按钮、无左缘把手）

> 状态：**早期计划文档（已被最终实现取代）**。最终方案改用 tvOS 18 原生 `TabView` + `.sidebarAdaptable`、部署目标 tvOS 18.0、删除页名胶囊与推荐页大标题，未实现本文档的 Gate A/Gate B 交付物；以 `docs/ui-redesign/HANDOFF.md` 为准。
> 工作目录：`/Users/maxiu/Documents/venera-tvos/.agents/worktrees/dsh-newui`

## 本轮调整（回应反馈）

1. **去掉页内标题按钮 `☰ 发现`**：页面标题恢复为普通文本标题，随内容滚动，不是按钮、不是固定栏。
2. **去掉左缘把手**：不再有任何贴边常驻触发物。
3. **不保留任何固定顶栏/大标题栏**：顶部不再有 96pt 栏、没有背景条、没有常驻行。页面顶部只保留内容流内的普通标题和该页原有动作，随内容一起滚走。
4. **抽屉只剩两种唤出方式**：
   - **Menu / 返回键**（tvOS 遥控器 Menu，空壳里是 Esc / “返回”键）：根页面按 Menu 打开抽屉；子页面 Menu 仍逐层返回；抽屉内 Menu 关闭。
   - **一个紧凑的 `☰` 图标按钮（72×72，quiet/icon 样式，无文字）**：并入该页已有的第一行内容（发现=源胶囊行首、搜索=搜索框行首、书架=头部行首、历史=列表头部行首、设置=侧栏分类顶部），随内容滚动，不单独占一行、不加背景栏。它是唯一可见入口，按下才打开抽屉。
5. 其余设计（抽屉规格、令牌、按钮角色、逐屏方案）不变。仍然**先只做 `docs/ui-redesign/` 空壳与 PNG，不改 App 代码**。

## 一、Gate A：可交互视觉空壳（批准后首先执行）

### 交付物

| 文件 | 内容 |
|---|---|
| `docs/ui-redesign/prototype/index.html` | 单文件、零依赖、零联网；1920×1080 逻辑舞台按视口等比缩放；CSS 变量写令牌、内联 SVG 图标、CSS 渐变占位封面；固定示例数据，纯静态空壳 |
| `docs/ui-redesign/mockups/*.png` | 无头 Chrome 渲染的 1920×1080 静态图：发现、发现+抽屉、搜索、书架、历史、设置、详情、按钮矩阵 |
| `docs/ui-redesign/README.md` | 如何打开、键盘操作、令牌速查、评审要点 |

空壳顶部另有一排**评审工具条**（切屏、开关抽屉、重置焦点），`?chrome=0` 隐藏，不进截图，不属于产品界面。不装依赖、不用外部字体或版权图片，中文用系统字体。

### 空壳可操作内容

- 屏：**发现、发现+抽屉、搜索、书架、历史、设置、漫画详情、按钮矩阵**（全部角色 × rest / focused / selected / disabled）。
- 焦点：方向键按视觉行列移动、Enter/点击激活、Esc 模拟 Menu。
- 抽屉：按 Esc 或点紧凑 `☰` 图标打开；上下选标签、Enter 切换并关闭；选当前标签回本页根部；Esc 关闭并回到打开前焦点。
- 页面顶部是滚动内容的一部分：滚到底可见标题与图标随内容滚走，此时仍可按 Esc 打开抽屉，证明没有固定顶栏依赖。
- 空壳是设计示意，不接 ViewModel、不连网络，不等价于 tvOS 焦点引擎；真实行为在 Gate B 用模拟器验证。

### 截图命令

```bash
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless --disable-gpu \
  --window-size=1920,1080 --hide-scrollbars --screenshot=<out.png> \
  "file://<abs>/docs/ui-redesign/prototype/index.html?screen=discover&drawer=0&chrome=0"
```

逐屏检查无溢出、无截断、焦点/选中/禁用可辨、抽屉不遮关键提示；最后 `git status --short` 确认只新增 `docs/ui-redesign/`。

## 二、导航设计

### 入口（仅两种，无任何常驻触发物）

| 入口 | 位置 | 行为 |
|---|---|---|
| **Menu / 返回键** | 系统按键，非屏幕元素 | 根页面按 Menu → 打开抽屉；子页面逐层返回；抽屉内 Menu → 关闭。根页面现有 `.onExitCommand { tabBarNavigator?.returnToTabBar() }` 全部改为打开抽屉 |
| **紧凑 `☰` 图标按钮** | 各根页面**第一行内容行首**，72×72，icon/quiet 样式，无文字、无独立背景栏；随内容滚动 | 按下打开抽屉。发现=源胶囊行首；搜索=搜索框行首；书架=源选择行首；历史=头部动作行首；设置=侧栏分类顶部（替换原“设置”文字标题） |

- **无固定顶栏、无标题按钮、无左缘把手、无手势**；页面标题为普通文本（`.title.weight(.bold)`，在内容流内），不加按钮外观、不加背景条。
- 一级页面的顶部动作（刷新、更多、源选择等）保持原位置并入内容流，随内容滚动。
- 子页面（详情、源内结果、设置子页、阅读器）不显示该图标，Menu 逐层返回；子页面要唤出抽屉需先返回到根页面（或由详情页的 `⋯` 等既有入口提供，不在本轮新增）。

```
发现（正常，全部随内容滚动）
┌───────────────────────────────────────────┐
│ [☰] [Komiic ✓] [拷贝漫画] [Picacg]        │ ← 图标在源胶囊行首，不是单独一栏
│ [分类浏览] [排行榜]                       │
│ 发现                                      │ ← 普通文本标题，可滚走
│ 第 1 架标题                               │
│ ┌────┐ ┌────┐ ┌────┐ ┌────┐ ┌────┐        │
│ │封面│ │封面│ │封面│ │封面│ │封面│        │
│ └────┘ └────┘ └────┘ └────┘ └────┘        │
└───────────────────────────────────────────┘
```

```
抽屉打开（来自任何根页面）
╔══════════════════════════════════╗
║ Venera                           ║
║ 导航                             ║
║ ┌──────────────────────────────┐ ║
║ │▍ ▣  发现                  ✓ │ ║ ← 当前项：accentSoft + 左条 + 勾
║ └──────────────────────────────┘ ║
║    ▢  搜索                       ║
║    ▢  书架                       ║
║    ▢  历史                       ║
║    ▢  设置                       ║
║                                  ║
║ 返回键 关闭                      ║
╚══════════════════════════════════╝
```

### 抽屉规格

- 宽 520，贴左满高，右侧两角 32（`UnevenRoundedRectangle`）；`.ultraThinMaterial` + `canvas` 加深、右缘 1pt 白 16%；全屏 scrim 黑 55%。
- 顶部 `Venera` + `导航`；底部 `返回键 关闭`；不显示计数/徽章。
- 5 行：发现 / 搜索 / 书架 / 历史 / 设置；行高 88、圆角 20、行距 12、左右 20；图标 32；标题 `.title3.weight(.semibold)`。
- 当前项：accentSoft 底 + 左侧 4×40 accent 条 + accent 文字/实心图标 + 右侧勾；聚焦项：近白底 + 深色文字；按下 0.97。
- 打开：自左滑入 520 + 淡入，`spring(0.34, 0.86)`；减弱动态效果时只做 0.2s 透明度过渡。内容不位移、不重排。
- 打开前先保存当前焦点；抽屉出现时内容 `.disabled(true)`、`.accessibilityHidden(true)`，scrim 不聚焦；焦点默认到当前标签行，`Task.yield()` 后兜底一次。
- 选择标签：设 `selectedTab` → 清该标签导航栈 → 关闭抽屉 → 聚焦首选入口。取消：回打开前焦点。选当前标签：回本标签根页。
- 首选入口：发现=首个源胶囊（无源为空态主按钮）、搜索=搜索框、书架=源选择按钮（未登录为登录主按钮）、历史=首张卡（空态为刷新）、设置=当前分类行。各根页面把共享命名空间传给其首选入口的 `.prefersDefaultFocus(true, in:)`；首选不可见时回退系统默认焦点。
- 覆盖层（LAN sheet、JS 对话框、全局 alert、阅读器）出现时禁止打开抽屉；抽屉打开时出现覆盖层或 `selectedTab` 被程序化改动，自动关闭。Toast/loading 在抽屉之上。
- 书架本地源抽屉保留 Play/Pause 快捷键、460 宽、焦点保存/恢复；与全局抽屉互斥、视觉统一。程序化切页（`handlePageJump`、详情页去书架）继续只改 `selectedTab`，Root 监听后重置焦点。
- `TVLayout.usableContentWidth = 1644`、网格算法、`AppTab`、`VeneraCore` 全部不改；抽屉是覆盖层。

## 三、设计系统（空壳与后续实现共用）

**深色影院 + 单一冷蓝强调 + 近白焦点。**

| 令牌 | 值 |
|---|---|
| canvas | `#0B0D12` |
| surface / raised / pressed | 白 6% / 10% / 14% |
| hairline | 白 14% |
| textPrimary / Secondary / Tertiary | 白 / 72% / 56% |
| accent | `#6EA8FF` |
| accentSoft / accentBorder | accent 18% / 65% |
| focusFill / focusInk | `#F5F8FC` / `#0B0D12` |
| onAccent | `#06111F` |
| destructive / destructiveOnFocus | `#FF6B6B` / `#B42318` |
| success / warning | 绿 / 橙 |

- **形状语法**：动作按钮=圆角矩形（20–24）；筛选/标签=胶囊（高 66）；行/磁贴/卡片=16–20 圆角；面板 32。
- **焦点**=近白实心 + 深色文字 + 轻光晕 + 1.03 倍（卡片 1.06）；**选中**=accentSoft + accent 边 + accent 文字 + 实心图标/勾。不只用颜色。
- **高度**：可聚焦下限 66；chip/quiet 66；secondary/icon/输入框 72；行 76；抽屉行 88；Primary 80；分段容器 72（段 60）。
- **间距**：4pt 网格；8/12/16/24/32/48；屏幕左右 48、上下 36（沿用）；区块间距 48；按钮行距 16。
- **字号**：页面标题 `.title.weight(.bold)`；区块标题 `.title3.weight(.bold)`；按钮/行 `.headline.weight(.semibold)`；正文/元数据 `.callout`；可操作文字不低于 `.footnote`；`.caption/.caption2` 只做装饰徽标。加载文案固定最小宽度、单行。
- **动效**：按下 0.97（0.12s）；焦点 spring(0.22, 0.82)；减弱动态效果时关闭缩放/位移。所有焦点样式 `.focusEffectDisabled()`。

### 按钮角色

| 角色 | 用途 | 尺寸 | 圆角 | 字体/图标 | 示例 |
|---|---|---|---|---|---|
| Primary | 每屏唯一主路径 | 高 80，最小宽 300 | 24 | headline semibold / 30 | 开始/继续阅读、登录、保存代理、提交评分 |
| Secondary | 并列动作、开关 | 高 72，最小宽 200 | 20 | headline medium / 26 | 收藏、刷新信息、尝试自动续登 |
| Quiet | 低权重动作 | 高 66 | 20 | callout semibold / 24 | 查看全文、查看更多、全选、清空历史（红） |
| FilterChip | 单选/多选筛选 | 高 66，胶囊 | 胶囊 | callout semibold / 24 | 源切换、标签、搜索源 |
| Icon | 纯图标 | 72×72 | 20 | 符号 28 | ☰、刷新、更多、关闭、上/下移 |
| ListRow | 导航/列表 | 高 76（抽屉 88） | 16（抽屉 20） | headline medium | 设置分类、源行、收藏夹行 |
| Tile | 章节/磁贴 | 最小 240×84 | 16 | callout semibold | 章节、收藏夹、星级 |
| Segmented | 2–4 互斥项 | 容器 72，段 60 | 24/18 | callout semibold | 排序方向、代理类型 |
| PosterCard | 海报 | 沿用 303×426 | 16 | 沿用 | 漫画卡、历史卡 |
| Field | 搜索/表单输入 | 高 72 | 24 | callout | 搜索框、代理表单 |

**状态优先级**：disabled > focused > selected > rest。

- Rest：Primary=accent 实心 + onAccent；Secondary=白 8% + hairline；Quiet=透明 + 次级文字；Destructive=红色文字/图标。
- Selected：accentSoft + 1.5pt accentBorder + accent 文字 + 实心图标/✓。
- Focused：focusFill + focusInk；缩放 1.03（卡片 1.06）；不改控件尺寸/描边宽度；破坏性用 destructiveOnFocus。
- Pressed：0.97 + surfacePressed。Disabled：38% 不透明度、不可聚焦、无阴影。Loading：保持宽度，`ProgressView` + 文案，禁重复触发。
- 图标按钮必须有 `accessibilityLabel`；开关加 `.isSelected` trait 与非颜色提示。

**排布规则**：每视口一个 Primary，位于动作行最左；破坏性不紧邻 Primary（进 `⋯` 或独立卡片）；动作行左对齐、间距 16、单行；超过 5 个把低频项收进 `⋯`；空态/错误态居中、至多一个 Primary；系统 alert 与 SwiftUI Menu 保持原生；只换样式不改既有焦点身份/顺序，几何调整与换皮分两步。

## 四、逐屏方案（摘要）

| 屏 | 顶部（内容流内，可滚走；无固定栏） | 主体改动 |
|---|---|---|
| **发现** | 源胶囊行首 `☰` 图标；源胶囊；分类浏览/排行榜 secondary；普通文本“发现”标题 | 源胶囊改单选 chip；浏览子页栏改 Segmented；刷新与 `⋯`（源排序）并入现有动作行；网格不变 |
| **搜索** | 搜索框行首 `☰` 图标；搜索框 72/24、最大宽 1200 | 取消=secondary；源筛选多选 chip + quiet“全选”；历史词=quiet 小胶囊 + 红色 quiet“清空历史”；结果“查看更多/筛选”=quiet + chevron |
| **书架** | 源选择行首 `☰` 图标；源选择按钮（secondary，最小 240，按开本地源抽屉）；普通文本标题 | 未登录态：icon + 说明 + Primary 登录 + secondary 自动续登 + quiet 扫码登录；收藏夹 ≤4 用 Segmented，多则 chip；本地源抽屉改新令牌、行高 80；刷新/`⋯`（含退出账号）并入头部动作 |
| **历史** | 头部动作行首 `☰` 图标；普通文本标题“历史”；secondary“刷新信息”（最小 240）+ `⋯`（红色清空历史，确认保留） | 删除常驻红色胶囊；“最近阅读（N 部）”作内容小标题；卡片与菜单不变 |
| **设置** | 侧栏分类顶部 `☰` 图标（替换原“设置”文字标题）+ 分类行改 ListRow（76/16，选中 accentSoft+左条） | 详情分卡片（圆角 24、白 5%、内边距 28、间距 24、最大宽 1280）；输入 72/24；代理类型/排序 Segmented；动作左对齐 Primary→secondary；破坏性单独成卡或进 `⋯`；饼图/轮播控件只换令牌 |
| **详情** | 无标题 | 动作两行：① Primary 阅读（最小 320×80，文案变长不改宽）+ secondary 收藏（220×72 开关态）；② quiet chip 式赞/评分/评论（66 高，按源能力显示）；章节头 quiet 排序切换；章节磁贴 Tile（84/16）；评分 5 个 72×72 星 + Primary 提交在前 |
| **评论/弹层** | 无 | 评论卡变普通卡；顶/踩/回复改 quiet chip；输入 72，Primary 发送在右；源排序 sheet 行 76，上/下移=图标按钮，置顶进 `⋯`；JS 对话框按插件 `action.style=="filled"` 映射 Primary/Secondary |
| **阅读器** | — | 只换皮：HUD 表面/圆角/按钮尺寸令牌；不改按钮数量、顺序、`ReaderHUDJumpSlot` 索引、手势与页面几何 |

旧样式迁移：按角色替换；`TVPillButtonStyle`（约 123 处）、`TVSidebarCategoryButtonStyle`、`BookshelfDrawerRowButtonStyle`、`TVCommentCardButtonStyle`、`TVTabBarItemButtonStyle` 最终全部删除（grep=0）；`TVPosterCardButtonStyle` 保留只改令牌。

## 五、Gate B：设计通过后的代码实现（仅列计划）

| 阶段 | 内容 | 退出条件 |
|---|---|---|
| 1 令牌与控件 | `DesignSystem/TVTheme.swift`、`TVButtons.swift`、`#if DEBUG` 画廊（`-TVDesignGallery`）；改 `TVPillSearchField` 外观 | 编译；画廊显示全部角色×状态；令牌单测 |
| 2 抽屉外壳 | 新增 `App/TVNavigationDrawer.swift`：`TVDrawerNavigator`（present/dismiss/popToRoot/focusRequest，替代 `TVTabBarNavigator`）、抽屉、紧凑 `☰` 入口（无标题栏、无把手）；改 `RootTabView.swift`（删 `topTabBar` 与 `TVTabBarItemButtonStyle`）与 5 个根页面 | 两种入口可用；Menu 关闭/选择/焦点恢复/清栈正确；`TVLayoutTests` 不变通过 |
| 3 一级页面 | 发现 → 搜索 → 书架 → 历史 → 设置逐屏换皮与排布 | 每屏模拟器 smoke；焦点行枚举与首选同步 |
| 4 详情与表单 | 详情、评论、sheet、设置详情、JS 对话框；清完旧样式调用 | 旧样式 grep=0，删除旧样式 |
| 5 阅读器 | HUD 换皮（仅样式/尺寸） | slot/索引/手势未变，模拟器进阅读器检查 |
| 6 收尾 | 更新 `docs/ARCHITECTURE.md` §5、README 目录与测试说明；保存模拟器截图 | 验收通过，未验证项如实标 NOT_RUN |

新增/改动文件均限于 `Sources/VeneraTVApp/` 与 `Tests/VeneraTVAppTests/`（Core 不动）。共享命名空间传入各根页面；`onChange(of: navigator.isPresented)` 恢复焦点；`onChange(of: navigator.popToRootRequest)` 清栈；Root 监听 `selectedTab` 调 `resetFocus`；`hasBlockingGlobalOverlay` 阻止打开。

## 六、Gate B 验证与验收

```bash
xcodegen generate
xcodebuild -project VeneraTV.xcodeproj -scheme VeneraTV \
  -destination 'platform=tvOS Simulator,id=B276D59C-158F-454C-A19C-AB3C641F9476' build
xcodebuild test -project VeneraTV.xcodeproj -scheme VeneraTV \
  -destination 'platform=tvOS Simulator,id=B276D59C-158F-454C-A19C-AB3C641F9476'
swift test
```

- 新增单测：`TVDesignSystemTests`（最小尺寸 ≥66、圆角/间距、accent/onAccent、focusFill/focusInk、destructiveOnFocus/focusFill 对比度 ≥4.5:1）；`TVDrawerNavigationTests`（present 幂等、覆盖层阻止、dismiss、选标签产生 pop/focus 请求）。现有 `TVLayoutTests` 不改断言。
- 模拟器手工清单：每个根页面用 Menu 与 `☰` 图标两种入口打开；Menu 关闭并恢复焦点；选择每个标签及当前标签；程序化跳转；滚到顶部内容滚走后仍可按 Menu 打开；空态；书架本地源抽屉；设置侧栏；详情两行动作；评论输入；评分/收藏夹/源排序 sheet；JS 对话框；阅读器 HUD；长文案与加载态；减弱动态效果。真机 Siri Remote 与真实带源页面无法验证时记 NOT_RUN。
- 验收：顶部无任何固定栏、无标题按钮、无左缘把手；抽屉两种入口有效；抽屉为覆盖层（`usableContentWidth==1644`，`TVLayoutTests` 通过）；旧样式 grep=0；每屏一个 Primary；焦点/选中可区分且有非颜色提示；五屏方案落地；阅读器仅换皮；构建/单测/画廊/清单通过。

## 七、假设与非目标

- 保持深色、中文、无第三方依赖；强调色取 `#6EA8FF`。~~tvOS 17+~~ → **最终实现为 tvOS 18.0+**（采用原生 `sidebarAdaptable` 所需）。
- ~~不做：tvOS 18 `sidebarAdaptable`~~ → **最终实现采用 tvOS 18 原生 `TabView` + `.sidebarAdaptable`**（用户确认，取代自建抽屉）；常驻左栏、全局边缘滑动手势、换肤、重画封面与 App Icon 仍不做。`VeneraCore` 保持原语义，未改路由行为。
- 风险：焦点引擎对几何与身份极敏感 → 先换皮、再排布、逐屏验证；禁用前保存焦点；空态首选不存在时回退。
- ~~本轮不改任何 App 文件~~ → 本分支已完成 Gate B 风格的 App 改动，最终范围与验证状态见 `docs/ui-redesign/HANDOFF.md`；Gate A 空壳/PNG 与 PLAN 中的 `TVTheme`/`TVButtons`/`TVDrawer*` 未实现，不作为本 PR 验收项。
