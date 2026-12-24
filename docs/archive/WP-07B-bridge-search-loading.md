# WP-07B：Bridge、聚合搜索与 Loading 生命周期

> 这是一张可直接交给独立 agent 的任务卡。先阅读 [COORDINATION.md](../agent-handoff/COORDINATION.md)，不要依赖聊天上下文。

## 1. 任务目标
在 WP-07A 的操作模型上补齐 HTTP Promise、搜索任务组和 JS loading 的取消与释放。

## 2. 前置条件/依赖
- WP-07A 已合入，取消接口和 reset 限制已冻结

## 3. 必读输入
- `WP-07A 交付报告`
- `Sources/VeneraCore/JSBridge/SendMessageBridge.swift`
- `Sources/VeneraCore/Services/AggregatedSearchService.swift`
- `Sources/VeneraCore/ViewModels/AppViewModel.swift`
- 总体计划：`docs/MODIFICATION_PLAN.md`

## 4. 建议 worktree 与分支
- Worktree：工作区根目录 `agent-worktrees/WP-07B`
- 分支：`wp/wp-07b-bridge-loading`
- 必须基于该任务前置依赖已合入后的最新集成分支，不得基于过期基线。

## 5. 允许写入的文件（Write scope）
- `Sources/VeneraCore/JSBridge/SendMessageBridge.swift`
- `Sources/VeneraCore/Services/AggregatedSearchService.swift`
- `Sources/VeneraCore/ViewModels/AppViewModel.swift`
- `Tests/VeneraCoreTests/JSBridgePromiseLifecycleTests.swift（新建）`
- `Tests/VeneraCoreTests/AggregatedSearchCancellationTests.swift（新建）`
- `Tests/VeneraCoreTests/JSLoadingLifecycleTests.swift（新建）`
- 交付报告：工作区根目录 `agent-reports/WP-07B.md`（不要提交到生产包）

## 6. 明确禁改范围
- `JSEngine.swift（除集成故障外不得修改）`
- `Discover/Search/Comments ViewModel（归 WP-03）`
- `ImageCacheService.swift（归 WP-08C）`
- 其他未列入 Write scope 的文件；若确需修改，停止相关部分并提交集成变更请求。

## 7. 按顺序执行的步骤
1. 先将 WP-07B 范围内尚未完成的行为写成失败测试，再调整 Bridge，不重复实现一套 operation registry。
2. 追踪异步 HTTP Task，Promise resolve/reject/取消后释放 pending 状态与其关联回调。
3. 聚合搜索取消时调用 group.cancelAll()，在子任务 await 前后检查取消；新搜索不得被旧代际继续占用。
4. 建立 loadingID ↔ callbackID 映射，AppViewModel 以 Set 管理活跃 loading ID，重复 cancel 不影响其他加载。
5. 正常 cancelLoading、用户取消、Promise 失败与 reset 都释放不再需要的 JS callback。
6. 跑 WP-07A、WP-01 和现有搜索契约测试，记录确实无法执行的 Apple 平台验证。

## 8. 必测场景与输出
- [ ] HTTP 完成与取消竞争。
- [ ] 永不 settle 的 Bridge Promise 清理。
- [ ] 取消聚合搜索后全部子任务结束。
- [ ] 重复/漏 cancelLoading 后计数正确。
- [ ] reset 后 callback registry 无旧回调。

## 9. 完成定义（DoD）
- [ ] 完成、失败、取消三条路径均有测试。
- [ ] 无重复 resume、activeJSLoadingCount 早清零或永久非零。
- [ ] 普通多源搜索结果与源顺序不变。
- [ ] `git diff --check` 通过；无越界修改；生产文件、测试文件和报告均位于指定位置。
- [ ] 所有测试都记录精确命令与 PASS / FAIL / NOT_RUN；未运行 Swift/Xcode/tvOS 验证不得声称通过。
- [ ] 使用 COORDINATION.md 的交付模板填写报告，列出提交哈希、接口变化、迁移/回滚影响和剩余风险。
