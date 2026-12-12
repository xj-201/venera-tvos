# WP-11B2：Manager 与 Parser 按源路由

> 这是一张可直接交给独立 agent 的任务卡。先阅读本目录的 [COORDINATION.md](COORDINATION.md)，不要依赖聊天上下文。

## 1. 任务目标
把现有 Manager/Parser 外观接到 runtime registry，保持 ViewModel 感知最小化，并先验证生命周期再接凭据隔离。

## 2. 前置条件/依赖
- WP-11B1 已合入，WP-11B1-INTERFACE.md 已冻结

## 3. 必读输入
- `WP-11B1 接口文档和测试`
- `Sources/VeneraCore/Sources/ComicSourceManager.swift`
- `Sources/VeneraCore/Sources/ComicSourceParser.swift`
- `现有搜索/收藏/账号调用测试`
- 总体计划：`docs/MODIFICATION_PLAN.md`

## 4. 建议 worktree 与分支
- Worktree：工作区根目录 `agent-worktrees/WP-11B2`
- 分支：`wp/wp-11b2-manager-parser`
- 必须基于该任务前置依赖已合入后的最新集成分支，不得基于过期基线。

## 5. 允许写入的文件（Write scope）
- `Sources/VeneraCore/Sources/ComicSourceManager.swift`
- `Sources/VeneraCore/Sources/ComicSourceParser.swift`
- `Tests/VeneraCoreTests/PluginRuntimeRoutingWP11B2Tests.swift（新建）`
- 交付报告：工作区根目录 `agent-reports/WP-11B2.md`（不要提交到生产包）

## 6. 明确禁改范围
- `SendMessageBridge.swift`
- `CookieStore.swift`
- `旧数据迁移实现（归 WP-11B4）`
- `ViewModel 文件，除非提交集成变更请求`
- 其他未列入 Write scope 的文件；若确需修改，停止相关部分并提交集成变更请求。

## 7. 按顺序执行的步骤
1. 保持 Parser 对 ViewModel 的现有 facade 方法，内部按 sourceKey 获取正确 runtime/parser，不要求 UI 了解 context。
2. 加载、导入、删除、启停、排序、重载分别接入 registry 的创建、禁用和销毁语义。
3. 所有 async 返回检查 runtime 代际与 sourceKey，旧 runtime 的 Promise 不得覆盖新 runtime 状态。
4. parse 时保留 descriptor 与文件路径兼容，loadAll/reload 不得遗留已删除源的 JS 注册。
5. 在 Bridge 仍为 scoped 改造前，明确临时安全状态；如果存在跨源窗口，不能将此阶段单独发布，必须在报告中阻止发布。
6. 运行正常搜索、账号、收藏、探索、详情和阅读 Hook 契约测试。

## 8. 必测场景与输出
- [ ] 两源独立 context 能正常执行各自功能。
- [ ] 删除/重载后旧 Promise 返回被丢弃。
- [ ] 重复 loadAll/reload 不保留已删除源。
- [ ] ViewModel 不需要修改源调用方式。
- [ ] 跨源数据安全问题在 WP-11B3 完成前不会通过其他路径扩大。

## 9. 完成定义（DoD）
- [ ] Manager/Parser 生命周期路由正确，未更改公共插件接口。
- [ ] WP-11B3 只需改 Bridge/Persistence/Cookie，无需再次重构 Manager 路由。
- [ ] 报告清楚列出本阶段与完整隔离之间的差距。
- [ ] `git diff --check` 通过；无越界修改；生产文件、测试文件和报告均位于指定位置。
- [ ] 所有测试都记录精确命令与 PASS / FAIL / NOT_RUN；未运行 Swift/Xcode/tvOS 验证不得声称通过。
- [ ] 使用 COORDINATION.md 的交付模板填写报告，列出提交哈希、接口变化、迁移/回滚影响和剩余风险。
