# WP-11B3：插件数据与 Cookie 隔离执行

> 这是一张可直接交给独立 agent 的任务卡。先阅读本目录的 [COORDINATION.md](COORDINATION.md)，不要依赖聊天上下文。

## 1. 任务目标
用原生 runtime 身份替代 JS 自报 sourceKey，拒绝跨源数据、设置、账号和 Cookie 访问。

## 2. 前置条件/依赖
- WP-11B2 已合入且生命周期路由测试通过
- WP-02 Cookie 基础规则已合入

## 3. 必读输入
- `Sources/VeneraCore/JSBridge/JSBridgeProtocols.swift`
- `SendMessageBridge.swift`
- `FileSourceDataPersistence.swift`
- `CookieStore.swift`
- `WP-11A 的域授权和兼容策略`
- 总体计划：`docs/MODIFICATION_PLAN.md`

## 4. 建议 worktree 与分支
- Worktree：工作区根目录 `agent-worktrees/WP-11B3`
- 分支：`wp/wp-11b3-cookie`
- 必须基于该任务前置依赖已合入后的最新集成分支，不得基于过期基线。

## 5. 允许写入的文件（Write scope）
- `Sources/VeneraCore/JSBridge/JSBridgeProtocols.swift`
- `Sources/VeneraCore/JSBridge/SendMessageBridge.swift`
- `Sources/VeneraCore/Sources/FileSourceDataPersistence.swift`
- `Sources/VeneraCore/Services/CookieStore.swift`
- `Tests/VeneraCoreTests/PluginDataIsolationWP11B3Tests.swift（新建）`
- `Tests/VeneraCoreTests/PluginCookieIsolationWP11B3Tests.swift（新建）`
- 交付报告：工作区根目录 `agent-reports/WP-11B3.md`（不要提交到生产包）

## 6. 明确禁改范围
- `ComicSourceManager/Parser（除非提交集成变更请求）`
- `旧数据迁移实现（归 WP-11B4）`
- `ViewModel 与 UI 文件`
- 其他未列入 Write scope 的文件；若确需修改，停止相关部分并提交集成变更请求。

## 7. 按顺序执行的步骤
1. Bridge 初始化时从原生 runtime 固定 sourceKey，load/save/delete/load_setting 不再信任 JS 消息提供的 key。
2. 跨源访问按 ADR 返回明确 JS 异常，不能用静默 null 伪装成数据不存在来掩盖授权失败。
3. 审计 Network.get/set/deleteCookies 和 HTTP 请求来源标记，按批准的域授权模型隔离；CDN/多域兼容必须走 ADR 机制。
4. 检查共享 Network 函数、ComicSource.sources、image hook 等全局面，确保另一源不能包装或替换。
5. 防止未来任何新增 data_key 变成特权通道；保留字处理采用明确清单并说明兼容原因。
6. 先写 A 攻击 B 的对抗性测试，再实现；保留合法单源登录、收藏和阅读 Hook 测试。

## 8. 必测场景与输出
- [ ] A 读写 B 的 data/settings/account 均被拒绝且产生诊断信息。
- [ ] A 获取/设置/删除 B 域 Cookie 被拒绝；合法 CDN 域按 ADR 工作。
- [ ] A 修改共享 Network/sources/image hook 不能影响 B。
- [ ] 伪造 __veneraSourceKey 不能提升权限。
- [ ] 合法单源登录和自动 reLogin 正常。

## 9. 完成定义（DoD）
- [ ] 所有对抗性跨源路径都有测试并被阻断。
- [ ] Bridge 权限来自原生 runtime，而非消息字段。
- [ ] 不需要 Manager/ViewModel 再次改动即可完成本层验收。
- [ ] `git diff --check` 通过；无越界修改；生产文件、测试文件和报告均位于指定位置。
- [ ] 所有测试都记录精确命令与 PASS / FAIL / NOT_RUN；未运行 Swift/Xcode/tvOS 验证不得声称通过。
- [ ] 使用 COORDINATION.md 的交付模板填写报告，列出提交哈希、接口变化、迁移/回滚影响和剩余风险。
