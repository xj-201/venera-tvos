# WP-11B1：每源 Plugin Runtime Registry

> 这是一张可直接交给独立 agent 的任务卡。先阅读本目录的 [COORDINATION.md](COORDINATION.md)，不要依赖聊天上下文。

## 1. 任务目标
先实现独立的每源 runtime 注册表与 lease 生命周期，不提前改 Manager/Parser 或迁移数据。

## 2. 前置条件/依赖
- WP-11A ADR 已获用户书面批准
- WP-07 与 WP-08 已集成，runtime 内存和取消预算明确

## 3. 必读输入
- `获批 docs/adr/0001-plugin-runtime-isolation.md`
- `docs/agent-handoff/DECISIONS.md`（D-002：不迁移旧数据，原迁移设计稿已删除）
- `JSEngine.swift`
- `ComicSourceManager.swift 仅用于设计，不得修改`
- 总体计划：`docs/MODIFICATION_PLAN.md`

## 4. 建议 worktree 与分支
- Worktree：工作区根目录 `agent-worktrees/WP-11B1`
- 分支：`wp/wp-11b1-plugin-runtime-registry`
- 必须基于该任务前置依赖已合入后的最新集成分支，不得基于过期基线。

## 5. 允许写入的文件（Write scope）
- `Sources/VeneraCore/Sources/PluginRuntime.swift（新建）`
- `Sources/VeneraCore/Sources/PluginRuntimeRegistry.swift（可并入前文件）`
- `Tests/VeneraCoreTests/PluginRuntimeRegistryWP11B1Tests.swift（新建）`
- `docs/agent-handoff/WP-11B1-INTERFACE.md（新建，冻结后续接口）`
- 交付报告：工作区根目录 `agent-reports/WP-11B1.md`（不要提交到生产包）

## 6. 明确禁改范围
- `ComicSourceManager.swift`
- `ComicSourceParser.swift`
- `SendMessageBridge.swift`
- `旧数据迁移格式`
- 其他未列入 Write scope 的文件；若确需修改，停止相关部分并提交集成变更请求。

## 7. 按顺序执行的步骤
1. 按 ADR 实现每源独立 JSVirtualMachine/JSContext/queue 的 runtime 容器，复用 WP-07 的取消模型。
2. registry 提供 get/create、lease、release、invalidate/destroy，并记录代际和 active operation 数。
3. 定义异步关闭策略：删除时先禁止新 lease，再取消或等待既有 lease，最后销毁 context，避免 use-after-free。
4. 实现最大活跃 runtime 数与淘汰策略；持 lease 的 runtime 不可被静默淘汰。
5. 只实现 registry 及 fake engine 测试，并用 WP-11B1-INTERFACE.md 冻结 Manager/Parser 需要的调用方法。
6. 报告 runtime 创建/销毁成本测量能力；Apple 平台未测量时标 NOT_RUN。

## 8. 必测场景与输出
- [ ] 同源并发只创建一个 runtime；不同源不共享 context。
- [ ] lease 阻止销毁；release 后按策略回收。
- [ ] invalidate 后旧代际无法申请新操作。
- [ ] 删除与正在运行的 Promise 竞争无悬挂/访问已释放 context。
- [ ] 超过 runtime 上限符合 ADR 淘汰策略。

## 9. 完成定义（DoD）
- [ ] Registry 可独立测试且不依赖 Manager 改造。
- [ ] 后续 WP-11B2/3 所需接口均有明确签名、线程/actor 归属与错误语义。
- [ ] 未修改任何旧插件数据或 Bridge 行为。
- [ ] `git diff --check` 通过；无越界修改；生产文件、测试文件和报告均位于指定位置。
- [ ] 所有测试都记录精确命令与 PASS / FAIL / NOT_RUN；未运行 Swift/Xcode/tvOS 验证不得声称通过。
- [ ] 使用 COORDINATION.md 的交付模板填写报告，列出提交哈希、接口变化、迁移/回滚影响和剩余风险。
