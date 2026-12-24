# WP-07A：JS Engine 取消核心与操作注册表

> 这是一张可直接交给独立 agent 的任务卡。先阅读 [COORDINATION.md](../agent-handoff/COORDINATION.md)，不要依赖聊天上下文。

## 1. 任务目标
先建立统一、可验证的 JS 操作生命周期，供后续 Bridge、搜索和 loading 修复复用。

## 2. 前置条件/依赖
- WP-01 已合入集成分支
- 现有 JSBridgeContractTests 的正常契约为兼容基线

## 3. 必读输入
- `Sources/VeneraCore/JSBridge/JSEngine.swift`
- `Sources/VeneraCore/JSBridge/JSBridgeProtocols.swift`
- `Tests/VeneraCoreTests/JSBridgeContractTests.swift`
- 总体计划：`docs/MODIFICATION_PLAN.md`

## 4. 建议 worktree 与分支
- Worktree：工作区根目录 `agent-worktrees/WP-07A`
- 分支：`wp/wp-07a-js-engine`
- 必须基于该任务前置依赖已合入后的最新集成分支，不得基于过期基线。

## 5. 允许写入的文件（Write scope）
- `Sources/VeneraCore/JSBridge/JSEngine.swift`
- `Sources/VeneraCore/JSBridge/JSOperation.swift（可选，新建）`
- `Tests/VeneraCoreTests/JSEngineCancellationCoreTests.swift（新建）`
- 交付报告：工作区根目录 `agent-reports/WP-07A.md`（不要提交到生产包）

## 6. 明确禁改范围
- `SendMessageBridge.swift（归 WP-07B）`
- `AggregatedSearchService.swift`
- `AppViewModel.swift`
- `ArrayBufferBridge.swift（归 WP-01）`
- 其他未列入 Write scope 的文件；若确需修改，停止相关部分并提交集成变更请求。

## 7. 按顺序执行的步骤
1. 盘点 evaluate、evaluateCompute、invokeImageOnResponse、invokeImageOnLoadFailed、reset 的所有 continuation 入口和出口，先写取消与竞争测试。
2. 实现 operation ID、once-completion、active registry 和完成清理；once 只能存储并 resume 一次，不得在锁内执行 continuation。
3. 用 withTaskCancellationHandler 将调用方取消转发到 JS 串行队列；所有入口在完成、抛错、取消路径都移除 registry。
4. 为永不 settle 的 Promise 提供协作式取消/超时语义；不得假装可以中断正在同步执行的 JavaScriptCore 死循环。
5. reset 使用代际或等价保护，旧 context 的回调不能在新 context 中转换结果；若 reset 暂不能安全支持，限制调用并写明原因。
6. 缓存 init.js 内容，仅在 reset 或配置变化时重新读盘，避免每次 evaluate 同步读取。
7. 冻结供 WP-07B 使用的取消/生命周期约定，并在交付报告中列出未实现的 Bridge 侧工作。

## 8. 必测场景与输出
- [ ] HTTP/JS Promise 未完成时取消。
- [ ] new Promise(() => {}) 后取消/超时。
- [ ] resolve、reject、cancel 三方竞争只完成一次。
- [ ] reset 后旧操作不得在新 context 落地。
- [ ] 连续 evaluate 不再重复读取 init.js。

## 9. 完成定义（DoD）
- [ ] 所有既有正常 JS 合约测试通过。
- [ ] 无 continuation 泄漏、重复 resume、死锁或跨队列 JSValue 访问。
- [ ] 同步 JS 死循环的限制写入报告，不虚称已经 watchdog 解决。
- [ ] `git diff --check` 通过；无越界修改；生产文件、测试文件和报告均位于指定位置。
- [ ] 所有测试都记录精确命令与 PASS / FAIL / NOT_RUN；未运行 Swift/Xcode/tvOS 验证不得声称通过。
- [ ] 使用 COORDINATION.md 的交付模板填写报告，列出提交哈希、接口变化、迁移/回滚影响和剩余风险。
