# WP-10B：LAN 连接与会话生命周期

> 这是一张可直接交给独立 agent 的任务卡。先阅读 [COORDINATION.md](../agent-handoff/COORDINATION.md)，不要依赖聊天上下文。

## 1. 任务目标
限制慢连接和空闲会话占用，保证 stop 取消现有连接与请求处理，而不改变下载安装策略。

## 2. 前置条件/依赖
- WP-10A 已合入，HTTP parser/renderer 接口稳定

## 3. 必读输入
- `WP-10A 交付报告`
- `Sources/VeneraCore/Services/LANCompanionServer.swift`
- `LANCompanionHTTPParser.swift`
- 总体计划：`docs/MODIFICATION_PLAN.md`

## 4. 建议 worktree 与分支
- Worktree：工作区根目录 `agent-worktrees/WP-10B`
- 分支：`wp/wp-10b-lan`
- 必须基于该任务前置依赖已合入后的最新集成分支，不得基于过期基线。

## 5. 允许写入的文件（Write scope）
- `Sources/VeneraCore/Services/LANCompanionServer.swift`
- `Sources/VeneraCore/Services/LANConnectionRegistry.swift（可选，新建）`
- `Tests/VeneraCoreTests/LANLifecycleWP10BTests.swift（新建）`
- 交付报告：工作区根目录 `agent-reports/WP-10B.md`（不要提交到生产包）

## 6. 明确禁改范围
- `NetworkClient.swift`
- `WP-10C 的 URL 下载限制和 Host/Origin 产品策略`
- `WP-10A parser/renderer 内部实现，除集成 bug 外`
- 其他未列入 Write scope 的文件；若确需修改，停止相关部分并提交集成变更请求。

## 7. 按顺序执行的步骤
1. 为 NWListener 连接建立注册表与明确状态，配置最大连接数和空闲读取超时并记录默认值理由。
2. 实现会话创建时间/到期时间，过期请求必须被拒绝，restart 生成新的 token 和期限。
3. 连接关闭、监听 stop 和 Server stop 时取消对应读取与请求 Task；不得让断开的客户端继续导入插件。
4. 验证 .waiting/.failed/.cancelled 和 Wi-Fi 地址变化等状态处理；无法静态验证的真机项列入手测。
5. 保持 handleHTTPRequest 的单元测试入口，无法真实 socket 测试的逻辑通过 registry/state fake 覆盖。

## 8. 必测场景与输出
- [ ] 最大连接数、空闲超时、会话过期、restart 后旧 token。
- [ ] 客户端断开和 stop 后请求任务取消。
- [ ] listener failed/cancelled 后状态清理。
- [ ] 正常 session 不受超时单位/时钟错误影响。

## 9. 完成定义（DoD）
- [ ] 慢连接无法无限占用资源，stop 后没有遗留连接或请求任务。
- [ ] 未改变源上传和 Cookie 导入正常流程。
- [ ] 真机特有 Network.framework 行为明确标为待验证。
- [ ] `git diff --check` 通过；无越界修改；生产文件、测试文件和报告均位于指定位置。
- [ ] 所有测试都记录精确命令与 PASS / FAIL / NOT_RUN；未运行 Swift/Xcode/tvOS 验证不得声称通过。
- [ ] 使用 COORDINATION.md 的交付模板填写报告，列出提交哈希、接口变化、迁移/回滚影响和剩余风险。
