# WP-09A：条漫窗口策略与布局短期优化

> 这是一张可直接交给独立 agent 的任务卡。先阅读 [COORDINATION.md](../agent-handoff/COORDINATION.md)，不要依赖聊天上下文。

## 1. 任务目标
先把条漫窗口计算提取为可测纯逻辑，并消除不产生实际变化的整章布局工作。

## 2. 前置条件/依赖
- 无代码依赖；与 WP-04 的文件范围保持分离

## 3. 必读输入
- `Sources/VeneraTVApp/Views/Reader/TVReaderHardwareViews.swift`
- `Sources/VeneraCore/ViewModels/ReaderViewModel.swift 仅用于理解窗口语义`
- 总体计划：`docs/MODIFICATION_PLAN.md`

## 4. 建议 worktree 与分支
- Worktree：工作区根目录 `agent-worktrees/WP-09A`
- 分支：`wp/wp-09a-window-policy`
- 必须基于该任务前置依赖已合入后的最新集成分支，不得基于过期基线。

## 5. 允许写入的文件（Write scope）
- `Sources/VeneraCore/ViewModels/ReaderWindowPolicy.swift（新建）`
- `Sources/VeneraTVApp/Views/Reader/TVReaderHardwareViews.swift`
- `Tests/VeneraCoreTests/ReaderWindowPolicyWP09ATests.swift（新建）`
- 交付报告：工作区根目录 `agent-reports/WP-09A.md`（不要提交到生产包）

## 6. 明确禁改范围
- `OnlineReaderView.swift`
- `ReaderViewModel.swift`
- `Full UICollectionView 重写（归 WP-09B）`
- 其他未列入 Write scope 的文件；若确需修改，停止相关部分并提交集成变更请求。

## 7. 按顺序执行的步骤
1. 把当前可见、预取、图片保留窗口的计算规则确认为纯函数，先覆盖 0/1 页、首尾、200/500 页。
2. 在硬件视图中复用纯策略，保证 UIKit index 与漫画逻辑页码不混淆。
3. 为 currentColumnWidth、knownAspectRatios 和 slotHeightConstraints 记录变化版本，无变化时不执行全章节高度重算。
4. 让 syncSlotStates 首先计算活跃范围，避免无意义更新远距离 slot。
5. 保持现有 representable 接口、翻滚手势、阅读进度上报和单击/双击行为。
6. 冻结 WP-09B 需要复用的窗口策略和测试，提供后续虚拟化改造点。

## 8. 必测场景与输出
- [ ] 空章节、单页、窗口边界、首尾与长章节。
- [ ] 宽度不变不重复计算，宽度/比例改变只更新必要 slot。
- [ ] 跳转中部后页码和阅读进度正确。
- [ ] 旧有页面加载、错误和预览窗口语义不回归。

## 9. 完成定义（DoD）
- [ ] 短期布局修复可独立审查和合入，不以尚未实现的虚拟化冒充完成。
- [ ] 纯逻辑与 UIKit 修改分离。
- [ ] 提供 WP-09B 可直接执行的接口说明。
- [ ] `git diff --check` 通过；无越界修改；生产文件、测试文件和报告均位于指定位置。
- [ ] 所有测试都记录精确命令与 PASS / FAIL / NOT_RUN；未运行 Swift/Xcode/tvOS 验证不得声称通过。
- [ ] 使用 COORDINATION.md 的交付模板填写报告，列出提交哈希、接口变化、迁移/回滚影响和剩余风险。
