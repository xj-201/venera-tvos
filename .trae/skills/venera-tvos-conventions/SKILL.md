---
name: "venera-tvos-conventions"
description: "VeneraTV (tvOS 18 SwiftUI/Swift 6/JSC) project conventions: focus, modals, concurrency, networking limits, test evidence. Invoke when editing Swift sources, docs, or build/test claims here."
---

# VeneraTV Project Conventions

VeneraTV 是 tvOS 18+ 原生 Swift 6 / SwiftUI 漫画阅读器，通过 JavaScriptCore + `Resources/init.js` 复用 Venera `.js` 漫画源插件。
改代码前先按本技能核对硬约束；需要完整背景时再读 `docs/ARCHITECTURE.md`、`docs/SOURCE_COMPATIBILITY.md`、`docs/TESTING.md`、`docs/ui-redesign/HANDOFF.md`、`docs/change-requests/PR-16.md`、`docs/adr/`。

## 0. 先看证据规则（任何“通过/修复”结论之前）

- 没有实际执行记录（命令 + 关键输出，如 `Executed N tests, with M failures`）的结论一律写 `NOT_RUN` + 原因，禁止写 PASS（`docs/TESTING.md` §0）。
- 本仓库默认开发容器是 Linux：没有 `xcodegen` / `xcodebuild` / tvOS SDK，也没有 Apple JavaScriptCore；能做的静态检查只有 `swiftc -parse <files>` 和 YAML 结构校验。
- `CI 全绿 ≠ 窗口化成立，也 ≠ 焦点正确`（`docs/TESTING.md` §5）。焦点、手势、4K 解码内存、LAN 联调只能真机验收。
- 报告测试数量必须同时给「focused N + 全量 M」；静态 `grep` 计数不能当执行数字（`docs/TESTING.md` §1）。
- 发布说明必须原样保留「仅安装可信来源的 `.js` 插件」安全提示（`docs/TESTING.md` §6，WP-11B 运行时隔离未完成）。

## 1. 平台与工程结构

- 部署目标 **tvOS 18.0**，Swift 6 语言模式，`SWIFT_STRICT_CONCURRENCY: complete`；不要再加 tvOS 17 兼容分支（`HANDOFF.md` 关键约束）。
- `Package.swift`（swift-tools-version 6.0）只声明 `VeneraCore` 与 `VeneraCoreTests`；`Sources/VeneraTVApp` 在 SwiftPM 之外，由 XcodeGen `project.yml` 生成 App target `VeneraTV` 与 hosted 测试 target `VeneraTVAppTests`。
- **不要把 App 层测试 target 加进 `Package.swift`**（会编译看不见 `VeneraTV` 的目标，直接搞挂 `swift test`）。
- `VeneraTV.xcodeproj` 是生成物且被 gitignore，不要提交；改工程配置只改 `project.yml`。
- 纯逻辑放 `Sources/VeneraCore` 并用 XCTest 覆盖（仓库只有 XCTest，没有 Swift Testing）；视图/组件放 `Sources/VeneraTVApp`，可脱离视图层的纯计算才放 `Tests/VeneraTVAppTests`。
- `Resources/init.js` 是 Venera 契约的逐字拷贝（1525 行），随 App bundle 打包；不要随手改，JSBridge 行为必须对齐 `docs/SOURCE_COMPATIBILITY.md`。

## 2. 焦点与 tvOS 导航（硬约束）

- 导航壳：`RootTabView` 用原生 `TabView` + `.tabViewStyle(.sidebarAdaptable)`，不恢复自建侧栏/顶部 TabBar（`HANDOFF.md`）。
- 多行页面统一走 `TVRowFocusCoordinator`（`.tvRowFocusNavigation(focus:orderedRows:...)`）；每行容器用 `.tvFullWidthFocusSection()`（全宽 + `.focusSection()`）。
- 面板入口不要只靠几何：
  - 有侧栏/TabBar 入口或全屏弹窗返回的面板，传 `snapToFirstRowOnExternalEntry: true`；协调器会记住上次聚焦项，弹窗关闭后恢复到打开它的控件（如设置页局域网助手 → 返回仍落在「局域网扫码助手」卡片）。
  - 不要重新引入「`onChange` 事后重定向 + suppress 标志」的写法（有竞态、会可见跳动）。
- 设置页侧栏入口门控（anti-pattern #25）：非选中分类按钮 `.disabled(focusedSidebarCategory == nil && !isSelected)`——焦点在右侧时只有所属分类可进，焦点在侧栏内时全部启用。不要改成无条件启用或按 `selectedCategory` 批量切换。
- `TVRowFocusItem` 的 `row/index/id` 是身份的一部分：`index` 不能依赖异步或条件数据（用固定槽位，如 `OnlineReaderView.ReaderHUDJumpSlot`），否则数据一到身份失配，焦点“凭空消失”。
- `TVWheelAdjustButton` 在 tvOS 是 UIKit 可聚焦胶囊（`UIViewRepresentable`，`canBecomeFocused = true`），**没有** `.focused(...)` 修饰符，焦点靠 `onFocusChanged` 手动同步；失焦且 `!isEditing` 时要延迟一帧清空绑定（见 `TVWheelAdjustControl.swift`），避免残留旧行身份。
- tvOS 上 `.disabled()` 会把视图移出焦点链：按钮动作用闭包内 `guard` 门控，或只在“入口门控”场景使用 dual-`@FocusState` 模式。
- 程序化改 `@FocusState` 要延后一帧：`Task { @MainActor in await Task.yield(); ... }`（参考 `SourceBookshelfView.closeSourceDrawer`）；同一更新周期内同步写会被丢弃。
- 自定义 ButtonStyle 用 `@Environment(\.isFocused)` 做视觉，并加 `.focusEffectDisabled()`；不要给 `Button`/`NavigationLink` 再加 `.focusable()`。
- 焦点无法用单测覆盖：改完在交付说明里列出真机手测项，不要用 CI 结果声称焦点正确。

## 3. 弹窗与通用控件

- 全屏弹窗统一 `.fullScreenCover` + `.tvModalBackdrop()`（`HANDOFF.md` §3）；不要回退 `.sheet` 做全屏内容（tvOS sheet 尺寸固定会裁剪）。
- 唯一例外：`TVWheelAdjustControl` 调节态的透明捕获层用 `.presentationBackground(.clear)`，不套 `.tvModalBackdrop()`（PR-16 授权）。
- 设置页开关统一 `TVKnobSwitch`（84×48，带 `label`/value/selected 无障碍属性），不要用系统 `Toggle`（tvOS 渲染成文字胶囊）。
- 代理输入框用 `TVAlignedTextField`，保存挂 `onEditingEnded` 自动保存，不要在 `onChange` 里逐键保存。
- 滚轮调节态：一次完整上下滑动最多 1 档；Select/返回退出后焦点回到胶囊（`TVWheelAdjustButton`）。

## 4. 并发与状态

- 模型是 `public Sendable`；ViewModel `@MainActor`；持有可变状态的服务用 `actor`（`ImageCacheService`、`HistoryStore`、`LANCompanionServer`、`LocalBookshelfStore`、`ComicSourceManager`）。
- `JSEngine` 用串行队列隔离 `JSContext`；JSBridge 跨线程传递必须 `Sendable`；`JSOperation` 用 generation 守卫、`cancelAll()` 排空 continuation。
- `@Observable` 同值赋值也会触发观察：焦点/状态回调里先 `guard old != new`（anti-pattern #27）。
- 异步数据到达时不要让延迟任务覆盖用户已做的焦点操作（参考 `ComicDetailView` 的 onMoveCommand 停止干预约定）。

## 5. 网络与安全边界

- 只有 App 级代理（HTTP/HTTPS + SOCKS5，全局默认 + 分源 `followGlobal`/`direct`/`proxied`）；不做 DNS 覆盖/流量拦截（`ARCHITECTURE.md` §1）。
- 响应体限额走 `NetworkResourceLimit`（javascript 32 MiB、image 64 MiB、lanSource/lanIndex 16 MiB）；LAN HTTP 解析限额：header 64 KiB、body 8 MiB、chunk 行 256 B、trailer 8 KiB。
- LAN 伴侣：一次性令牌鉴权、最多 8 连接、30s 空闲超时、15min 会话 TTL（`LANLifecycleDefaults`）。
- 私网/回环地址允许作为源安装目标是产品决策（WP-10C），不要擅自“修复”。
- 不要记录 Cookie/Token/密码；Cookie 作用域有 `CookieStoreScopeTests` 守护。
- 已登记的已知限制（`docs/TESTING.md` §4.2：WP-07B/08A/10C/10A/09A/09B/TL-07）不要悄悄改代码“顺手修”，需要单独立项。

## 6. 文档与变更流程

- 改动涉及文档已描述的行为时，同一变更内同步更新对应文档（如 `docs/TESTING.md` 手测清单、`HANDOFF.md` 约束、`docs/SOURCE_COMPATIBILITY.md` 兼容矩阵）。
- 架构决策记入 `docs/adr/`；需要例外授权（如不套 `.tvModalBackdrop()`）在 `docs/change-requests/` 留记录。
- 交付前自检：`swiftc -parse` 改动文件；确认没把生成物（`.xcodeproj`、`DerivedData`、`build-output`、`agent-reports/`）带入提交；在总结里区分「已执行证据」与「NOT_RUN / 需真机验证」。
