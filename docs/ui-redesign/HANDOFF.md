# 交接文档 · UI 重设计最终实现状态（2026-12-24）

> 本文档取代早先"自建左侧栏 / tvOS 17"版本，描述当前 `dsh-newui` 分支的**实际实现**。

## 一句话现状

导航采用 **tvOS 18 原生 `TabView` + `.tabViewStyle(.sidebarAdaptable)`**（5 个标签：推荐 / 搜索 / 书架 / 历史 / 设置），部署目标为 **tvOS 18.0**；不再有自建侧栏、页名胶囊、`TVSidebarNavigator` / `TVSidebarView` 文件，也不再有 `TVTabBarNavigator` / 顶部 TabBar。

## 最终方案（用户确认）

1. **导航**：从自建 `TVSidebar*` 覆盖层方案回退为原生 tvOS 18 `sidebarAdaptable`，因为用户明确要求使用 tvOS 18 官方侧栏 API；随之将部署目标从 17.0 升到 18.0。原生侧栏选中态会折叠为系统悬浮胶囊，属系统行为，不再自建。
2. **页名胶囊与标题**：全部 5 个页面的页名胶囊已删除；推荐页顶部「推荐页」大标题删除；侧栏「搜索」标签文字由「聚合搜索」改为「搜索」。`Color.veneraAccent` 已删除。
3. **全屏弹窗**：LAN 扫码助手、评论、收藏夹选择、评分、作品简介、回复弹窗由 `.sheet` 改为 `.fullScreenCover`，背景统一 `.tvModalBackdrop()`（`ultraThinMaterial` + 黑 45% 压暗）。tvOS 的 sheet 尺寸固定且无公开 API 调整，内容会被裁剪。
4. **设置页**：
   - 删除各分类顶部标题（保留 1pt 透明锚点 `settings-detail-top` 供回顶滚动），左侧分类与右侧内容顶部对齐（43pt）。
   - 右侧滚动区域加 28pt 连续圆角裁剪（`clipShape(RoundedRectangle(cornerRadius: 28))`）。
   - 列表外观：每行数量滚轮显示「N 本」；「卡片标题下方展示字段」括号说明移到标题下方小字。
   - 缓存管理：清空按钮文案「清空缓存」；自动清理上限/间隔为固定 160 等宽胶囊按钮（曾尝试自建滑杆，因交互/需求改为等宽胶囊并已删除滑杆代码）。
   - 关于：说明文字删除结尾"网络请求使用系统路由网络。"；新增本项目与上游 Venera 仓库二维码。
   - 代理设置：标题「全局代理」，去掉摘要小字；协议按钮与地址/端口同一行；用户名/密码各固定 320 宽；删除「保存代理」按钮，改为**输入结束（`onEditingEnded`）自动保存**并在端口非法时显示行内红字校验提示；「重置」按钮移到用户名/密码行右侧；全局开关靠右。
   - 分源代理：标题「分源代理」，小字「开启后该源独立使用代理，不受全局开关影响；关闭则跟随全局」。
   - 开关控件：新增自建横向拨钮 `TVKnobSwitch`（84×48，带 accessibility label/value），替换 tvOS 上会渲染成「打开/关闭」文字胶囊的系统 `Toggle`（全局代理、分源代理、自动清理缓存、小字提示说明、源详情代理策略与布尔源参数）。阅读设置的两个开关保留原胶囊按钮。
   - 代理输入框：`TVAlignedTextField` 使用 UIKit `UITextField` 的 `contentVerticalAlignment = .center` 与端口 `textAlignment = .center`。

## 代理状态文案

- Core 的 `SettingsViewModel.effectiveProxyStatusText(for:)` **保持原语义**（`.direct` 仍返回「直连（不使用代理）」，`Wave7ProxyCacheAndReaderModeTests` 断言不变）。
- 设置页显示层新增 `SettingsViewModel.proxyStatusCaption(for:)`（定义在 `SettingsView.swift` 扩展）：全局代理开启时，所有源行统一显示「跟随全局（已开启 · host:port）」或「跟随全局（未配置服务器）」，与分源开关无关；实际路由仍按 `NetworkClient.shouldUseProxy` 执行。
- 因此 `VeneraCore` 在本分支**没有**行为改动（仅 tvOS 18 部署目标相关配置在工程层调整）。

## 与早期 `PLAN.md` 的关系

早期 `PLAN.md`（自建抽屉 + ☰ 图标 + tvOS 17 + 不做 sidebarAdaptable）已被本最终方案取代并删除；其 Gate A/Gate B 交付物（prototype/mockups、`TVTheme`/`TVButtons`、`TVDrawer*`、相关测试）未实现，也不作为验收项。本文件是 UI 重做的唯一最终说明。

## 验证证据（按 `docs/TESTING.md`）

- 当前环境（Linux 云端容器）无法运行 `xcodegen` / `xcodebuild` / `swift test`：构建、模拟器测试、Core 测试均记为 **NOT_RUN**。
- 已执行的静态检查：改动 Swift 文件 `swiftc -parse` 全部通过；`git merge-tree` 验证与 `main` 无冲突。
- 合入前需在 macOS 上补跑并附命令与实际输出/日志：`xcodegen generate`、`xcodebuild build`（tvOS 18 模拟器）、`xcodebuild test`、`swift test`。

## 关键约束（给后续会话）

- 部署目标：`Package.swift` / `project.yml` / `README.md` 均为 tvOS 18.0；勿再按 tvOS 17 添加兼容分支。
- 导航：`RootTabView` 使用原生 `TabView` + `.sidebarAdaptable`，标签为 推荐 / 搜索 / 书架 / 历史 / 设置；不恢复 `TVTabBarNavigator` 与顶部 TabBar。
- 弹窗：新增模态使用 `.fullScreenCover` + `.tvModalBackdrop()`，不要回退 `.sheet`。
  例外：`TVWheelAdjustControl` 调节态的 `fullScreenCover` 是不可见的输入捕获层（非视觉模态，不能压暗或模糊其下画面），使用 `.presentationBackground(.clear)`，不套 `.tvModalBackdrop()`；豁免理由与授权记录见 `docs/change-requests/PR-16.md`。
- 开关：设置页开关统一用 `TVKnobSwitch` 并提供 `label`；不要用系统 `Toggle`（tvOS 会显示文字胶囊）。
- 输入框：代理相关输入使用 `TVAlignedTextField`，自动保存挂在 `onEditingEnded`，不要在 `onChange` 里逐键保存。
