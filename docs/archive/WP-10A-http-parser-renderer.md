# WP-10A：LAN HTTP 解析器与页面渲染器提取

> 这是一张可直接交给独立 agent 的任务卡。先阅读 [COORDINATION.md](../agent-handoff/COORDINATION.md)，不要依赖聊天上下文。

## 1. 任务目标
把自实现 LAN HTTP 中可独立验证的解析与 HTML 部分拆成 internal 深模块，公共 Server 接口保持稳定。

## 2. 前置条件/依赖
- 无强制代码依赖，但WP-10B 必须基于本任务结果

## 3. 必读输入
- `Sources/VeneraCore/Services/LANCompanionServer.swift`
- `Tests 中现有 LAN 构造方式`
- `docs/SOURCE_COMPATIBILITY.md 的 LAN 登录说明`
- 总体计划：`docs/MODIFICATION_PLAN.md`

## 4. 建议 worktree 与分支
- Worktree：工作区根目录 `agent-worktrees/WP-10A`
- 分支：`wp/wp-10a-lan-http`
- 必须基于该任务前置依赖已合入后的最新集成分支，不得基于过期基线。

## 5. 允许写入的文件（Write scope）
- `Sources/VeneraCore/Services/LANCompanionHTTPParser.swift（新建）`
- `Sources/VeneraCore/Services/LANCompanionPageRenderer.swift（新建）`
- `Sources/VeneraCore/Services/LANCompanionServer.swift（仅最小调用适配）`
- `Tests/VeneraCoreTests/LANParserWP10ATests.swift（新建）`
- `Tests/VeneraCoreTests/LANRendererWP10ATests.swift（新建）`
- 交付报告：工作区根目录 `agent-reports/WP-10A.md`（不要提交到生产包）

## 6. 明确禁改范围
- `NetworkClient.swift`
- `连接上限、TTL 等 WP-10B 行为变更`
- `下载限制实现（归 WP-10C）`
- 其他未列入 Write scope 的文件；若确需修改，停止相关部分并提交集成变更请求。

## 7. 按顺序执行的步骤
1. 保持 start/stop/eventStream/handleHTTPRequest 签名兼容，将完整 header/body 解析和 HTML/CSS/JS 字符串移入 internal 模块。
2. 确保解析是线性复杂度，不能接受重复或冲突 Content-Length，不能把缺失 body 当成有效空 JSON。
3. chunked 可选择正确实现或明确 411/501；在任务中只选一种并完整测试，不得丢弃实际 body 后报误导错误。
4. 保持现有手机端 TOKEN、来源选择、Cookie 和文件上传 DOM 契约；源名称和描述必须转义。
5. 写无需 socket 的解析与 renderer 测试，并在报告中给出保留的兼容限制。

## 8. 必测场景与输出
- [ ] 正常 Content-Length、缺失/重复/冲突长度、header 不完整、8MiB 边界。
- [ ] chunked 按所选策略验证。
- [ ] 恶意源名称和描述不形成 HTML 注入。
- [ ] 普通手机 HTML 中必要元素和 fetch URL 保持存在。

## 9. 完成定义（DoD）
- [ ] 主要解析分支不依赖真实 socket 即可测试。
- [ ] 公共 Server 流程除明确错误语义改进外保持兼容。
- [ ] WP-10B 可在新模块上实现连接生命周期而无需再次搬运 HTML。
- [ ] `git diff --check` 通过；无越界修改；生产文件、测试文件和报告均位于指定位置。
- [ ] 所有测试都记录精确命令与 PASS / FAIL / NOT_RUN；未运行 Swift/Xcode/tvOS 验证不得声称通过。
- [ ] 使用 COORDINATION.md 的交付模板填写报告，列出提交哈希、接口变化、迁移/回滚影响和剩余风险。
