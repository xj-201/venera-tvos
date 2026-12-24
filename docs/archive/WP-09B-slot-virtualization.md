# WP-09B：Webtoon Slot 窗口化/复用

> 这是一张可直接交给独立 agent 的任务卡。先阅读 [COORDINATION.md](../agent-handoff/COORDINATION.md)，不要依赖聊天上下文。

## 1. 任务目标
把真实图片 View 数量从章节页数 O(n) 降为窗口大小 O(1)，同时保持滚动位置与页面状态正确。

## 2. 前置条件/依赖
- WP-09A 已合入，窗口策略及生命周期约定稳定

## 3. 必读输入
- `WP-09A 交付报告`
- `TVReaderHardwareViews.swift`
- `ReaderWindowPolicy.swift`
- 总体计划：`docs/MODIFICATION_PLAN.md`

## 4. 建议 worktree 与分支
- Worktree：工作区根目录 `agent-worktrees/WP-09B`
- 分支：`wp/wp-09b-webtoon-slot`
- 必须基于该任务前置依赖已合入后的最新集成分支，不得基于过期基线。

## 5. 允许写入的文件（Write scope）
- `Sources/VeneraTVApp/Views/Reader/TVReaderHardwareViews.swift`
- `Sources/VeneraTVApp/Views/Reader/WebtoonSlotWindowController.swift（可选，新建）`
- `Tests/VeneraCoreTests/WebtoonWindowVirtualizationTests.swift（新建，若逻辑可独立）`
- 交付报告：工作区根目录 `agent-reports/WP-09B.md`（不要提交到生产包）

## 6. 明确禁改范围
- `OnlineReaderView.swift`
- `ReaderViewModel.swift`
- `与单击/双击缩放相关的 WP-12 行为改动`
- 其他未列入 Write scope 的文件；若确需修改，停止相关部分并提交集成变更请求。

## 7. 按顺序执行的步骤
1. 在轻量等高占位窗口和 UICollectionView 复用之间选择一种；默认优先改动较小的占位窗口，除非测量证明不足以满足要求。
2. 先用测试锁定当前页码、contentOffset、比例后到达、章节切换和失败重试行为。
3. 只为可见窗口及明确余量创建真实 WebtoonSlotView；离开窗口时取消图片工作并回收视图状态。
4. 窗口外保留准确高度信息，比例异步到达时只校正必要占位，避免整章跳动。
5. 复用 WP-09A 的窗口策略，不复制另一套窗口常量。
6. 使用 200/500 页测试章节记录实际子视图/约束数量，提供 Instruments 前后数据；无 Apple 环境时明确 NOT_RUN。

## 8. 必测场景与输出
- [ ] 任意滚动位置的真实图片 View 数有上限。
- [ ] 快速拖动、中部跳转、列宽改变、章节切换后位置正确。
- [ ] 窗口回收后旧图不串页，失败页显式状态保持。
- [ ] 页面比例后到达不会导致全量重建。

## 9. 完成定义（DoD）
- [ ] 真实图片 View/高度计算不再随章节页数线性增长。
- [ ] 不引入第二套滚动架构或公共接口变化。
- [ ] 性能改善有真实计数；无真机数据时只声明结构性改善。
- [ ] `git diff --check` 通过；无越界修改；生产文件、测试文件和报告均位于指定位置。
- [ ] 所有测试都记录精确命令与 PASS / FAIL / NOT_RUN；未运行 Swift/Xcode/tvOS 验证不得声称通过。
- [ ] 使用 COORDINATION.md 的交付模板填写报告，列出提交哈希、接口变化、迁移/回滚影响和剩余风险。
