# WP-08C：ImageCache 下载登记与缓存生命周期

> 这是一张可直接交给独立 agent 的任务卡。先阅读 [COORDINATION.md](../agent-handoff/COORDINATION.md)，不要依赖聊天上下文。

## 1. 任务目标
修复同 key 下载去重、等待者取消与缓存写入的所有权，不预设此前静态推断一定正确。

## 2. 前置条件/依赖
- WP-01 已合入；WP-08A 可并行，本任务不得依赖其新接口

## 3. 必读输入
- `Sources/VeneraCore/Services/ImageCacheService.swift`
- `Tests/VeneraCoreTests/Wave4CachePerSourceAndPreviewTests.swift`
- `Tests/VeneraCoreTests/Wave7ProxyCacheAndReaderModeTests.swift`
- `ReaderViewModel.swift 的预加载取消调用，仅供理解`
- 总体计划：`docs/MODIFICATION_PLAN.md`

## 4. 建议 worktree 与分支
- Worktree：工作区根目录 `agent-worktrees/WP-08C`
- 分支：`wp/wp-08c-imagecache`
- 必须基于该任务前置依赖已合入后的最新集成分支，不得基于过期基线。

## 5. 允许写入的文件（Write scope）
- `Sources/VeneraCore/Services/ImageCacheService.swift`
- `Tests/VeneraCoreTests/ImageCacheLifecycleWP08CTests.swift（新建）`
- 交付报告：工作区根目录 `agent-reports/WP-08C.md`（不要提交到生产包）

## 6. 明确禁改范围
- `NetworkClient.swift`
- `ImageManipulationBridge.swift`
- `ReaderViewModel.swift`
- `JSEngine.swift`
- 其他未列入 Write scope 的文件；若确需修改，停止相关部分并提交集成变更请求。

## 7. 按顺序执行的步骤
1. 使用可控 loader 编写当前语义测试：同 key 两个等待者、底层下载取消、首个/全部等待者取消、下载完成后缓存写入。
2. 根据实测语义设计 Entry/owner：下载登记只在底层任务终结时移除，不能随任一等待者返回而提前消失。
3. 明确等待者取消是否影响共享下载；若采用引用计数，只有最后一个等待者离开才允许取消共享下载。
4. 统一缓存写入位置：成功下载只写一次；错误和用户取消是否写入保持明确、可测。
5. 保留内存/磁盘容量限制、图片 Hook、重试与降采样的既有行为。
6. 在报告中附时序图和原实现实测结果，不以静态猜测替代 Swift Task 语义证据。

## 8. 必测场景与输出
- [ ] 两个并发等待者只有一个下载。先返回/取消一个等待者，另一个仍取得结果且登记不早删。
- [ ] 最后等待者离开时按定义清理或取消。
- [ ] 成功只写一次缓存，失败不写坏数据。
- [ ] 容量/LRU/自动清理旧测试通过。

## 9. 完成定义（DoD）
- [ ] 下载登记、缓存写入和 waiter cancel 的所有权清晰且有时序测试。
- [ ] 无重复下载、 Task 泄漏或缓存抖动回归。
- [ ] 不重写缓存磁盘格式和网络协议。
- [ ] `git diff --check` 通过；无越界修改；生产文件、测试文件和报告均位于指定位置。
- [ ] 所有测试都记录精确命令与 PASS / FAIL / NOT_RUN；未运行 Swift/Xcode/tvOS 验证不得声称通过。
- [ ] 使用 COORDINATION.md 的交付模板填写报告，列出提交哈希、接口变化、迁移/回滚影响和剩余风险。
