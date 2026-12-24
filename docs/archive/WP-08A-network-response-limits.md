# WP-08A：NetworkClient 响应资源上限

> 这是一张可直接交给独立 agent 的任务卡。先阅读 [COORDINATION.md](../agent-handoff/COORDINATION.md)，不要依赖聊天上下文。

## 1. 任务目标
为网络和后续 LAN 下载提供可组合的字节预算接口，防止完整读入超限响应。

## 2. 前置条件/依赖
- WP-01 已合入，正常网络兼容行为有基线

## 3. 必读输入
- `Sources/VeneraCore/Services/NetworkClient.swift`
- `Sources/VeneraCore/JSBridge/JSBridgeProtocols.swift`
- `LANCompanionServer.swift 仅用于确认调用方，不得修改`
- 总体计划：`docs/MODIFICATION_PLAN.md`

## 4. 建议 worktree 与分支
- Worktree：工作区根目录 `agent-worktrees/WP-08A`
- 分支：`wp/wp-08a-networkclient`
- 必须基于该任务前置依赖已合入后的最新集成分支，不得基于过期基线。

## 5. 允许写入的文件（Write scope）
- `Sources/VeneraCore/Services/NetworkClient.swift`
- `Sources/VeneraCore/Services/NetworkResourceLimit.swift（可选，新建）`
- `Tests/VeneraCoreTests/NetworkResponseLimitWP08ATests.swift（新建）`
- 交付报告：工作区根目录 `agent-reports/WP-08A.md`（不要提交到生产包）

## 6. 明确禁改范围
- `LANCompanionServer.swift（归 WP-10C）`
- `ImageCacheService.swift（归 WP-08C）`
- `CookieStore.swift（归 WP-02）`
- 其他未列入 Write scope 的文件；若确需修改，停止相关部分并提交集成变更请求。

## 7. 按顺序执行的步骤
1. 设计用途明确的响应预算类型和默认值，至少区分普通 JS 请求、图片、LAN 源与索引；默认值及兼容性理由写入代码注释和报告。
2. 在完整 Buffer 不可避免的现有 Hook 路径先执行下载限制，不把本任务描述成全面流式化。
3. 同时校验 Content-Length 与真实累计字节；无响应头、谎报较小响应头和 chunked 也必须受控。
4. 超预算时主动取消底层请求并返回可识别错误，不能先完整读入再判断。
5. 保留代理选择、Cookie、重定向和既有 public 方法兼容；必要的新参数使用有默认值的增量接口。
6. 冻结 WP-10C 需要的调用方式和预算名称，并附一份最小调用示例。

## 8. 必测场景与输出
- [ ] 普通响应不受影响。
- [ ] 声明超大 Content-Length 立即拒绝。
- [ ] 未声明长度但真实字节超限。
- [ ] 声明小长度但真实字节超限。
- [ ] 预算刚刚等于阈值、阈值加一、重定向链和取消。

## 9. 完成定义（DoD）
- [ ] 超限路径不分配完整超限 Data。
- [ ] 错误类型可区分用户取消和资源超限。
- [ ] WP-10C 无需再修改 NetworkClient 即可接入。
- [ ] `git diff --check` 通过；无越界修改；生产文件、测试文件和报告均位于指定位置。
- [ ] 所有测试都记录精确命令与 PASS / FAIL / NOT_RUN；未运行 Swift/Xcode/tvOS 验证不得声称通过。
- [ ] 使用 COORDINATION.md 的交付模板填写报告，列出提交哈希、接口变化、迁移/回滚影响和剩余风险。
