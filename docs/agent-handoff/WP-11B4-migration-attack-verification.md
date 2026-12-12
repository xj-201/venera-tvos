# WP-11B4：隔离迁移、回滚与最终对抗验证

> 这是一张可直接交给独立 agent 的任务卡。先阅读本目录的 [COORDINATION.md](COORDINATION.md)，不要依赖聊天上下文。

## 1. 任务目标
在运行时和数据隔离已有效的前提下迁移旧用户数据并完成性能、兼容和发布证据。

## 2. 前置条件/依赖
- WP-11B1/B2/B3 均已合入
- WP-11A 的迁移与回滚方案已获批准

## 3. 必读输入
- `docs/PLUGIN_ISOLATION_MIGRATION.md`
- `FileSourceDataPersistence.swift`
- `CookieStore.swift`
- `AccountModels.swift`
- `全部 WP-11B 前序报告和测试`
- 总体计划：`docs/MODIFICATION_PLAN.md`

## 4. 建议 worktree 与分支
- Worktree：工作区根目录 `agent-worktrees/WP-11B4`
- 分支：`wp/wp-11b4-migration-verification`
- 必须基于该任务前置依赖已合入后的最新集成分支，不得基于过期基线。

## 5. 允许写入的文件（Write scope）
- `Sources/VeneraCore/Models/AccountModels.swift（仅按 ADR 必需）`
- `Sources/VeneraCore/Sources/FileSourceDataPersistence.swift（仅迁移逻辑）`
- `Sources/VeneraCore/Services/CookieStore.swift（仅迁移逻辑）`
- `Tests/VeneraCoreTests/PluginIsolationMigrationWP11B4Tests.swift（新建）`
- `Tests/VeneraCoreTests/PluginIsolationPerformanceWP11B4Tests.swift（新建）`
- `docs/PLUGIN_ISOLATION_MIGRATION.md（更新实际迁移结果）`
- `docs/agent-handoff/WP-11B4-VERIFICATION.md（新建验证报告）`
- 交付报告：工作区根目录 `agent-reports/WP-11B4.md`（不要提交到生产包）

## 6. 明确禁改范围
- `重新设计 runtime registry 或 Manager 路由`
- `未经 ADR 批准的存储格式变更`
- `以提升性能为由删除旧数据或关闭隔离`
- 其他未列入 Write scope 的文件；若确需修改，停止相关部分并提交集成变更请求。

## 7. 按顺序执行的步骤
1. 实现可重复执行的迁移：先备份、预检、逐项迁移、完整性校验、原子提交；中断后再次启动可恢复。
2. 保留旧源设置、账号、localStorage 和历史；任何单项失败按 ADR 回滚或保留旧后端，不静默清空登录态。
3. 对空文件、损坏 JSON、部分迁移、未知新版本、重复执行和迁移中崩溃补测试。
4. 运行全部 WP-11A 攻击矩阵以及现有插件搜索、收藏、评论、图片 Hook 合同测试。
5. 比较多源启动时间、稳态 runtime 数、峰值内存和聚合搜索完成时间，保留原始数据。
6. 整理发布限制：同步死循环、可信域授权、残余 LAN 风险和回滚步骤，写入 WP-11B4-VERIFICATION.md。

## 8. 必测场景与输出
- [ ] 完整旧数据迁移及重启；重复执行不会复制或丢数据。
- [ ] 损坏/部分迁移可回滚且不会静默重置账号。
- [ ] 全部跨源攻击测试通过且正常插件矩阵通过。
- [ ] 性能不超 ADR 预算；若环境不支持，结果标 NOT_RUN 而非编造改善。

## 9. 完成定义（DoD）
- [ ] 迁移具备原子性、幂等性、可恢复性和回滚证据。
- [ ] 功能、安全和资源三类验收材料齐全。
- [ ] 只有本阶段与前序全部通过后才可将插件隔离标为完整实现。
- [ ] `git diff --check` 通过；无越界修改；生产文件、测试文件和报告均位于指定位置。
- [ ] 所有测试都记录精确命令与 PASS / FAIL / NOT_RUN；未运行 Swift/Xcode/tvOS 验证不得声称通过。
- [ ] 使用 COORDINATION.md 的交付模板填写报告，列出提交哈希、接口变化、迁移/回滚影响和剩余风险。
