# WP-10C：LAN 源与索引下载安全

> 这是一张可直接交给独立 agent 的任务卡。先阅读 [COORDINATION.md](../agent-handoff/COORDINATION.md)，不要依赖聊天上下文。

## 1. 任务目标
把 WP-08A 的资源预算接入 LAN URL 安装和索引获取，并补齐授权下载路径的安全测试。

## 2. 前置条件/依赖
- WP-08A 已合入并冻结接口
- WP-10A、WP-10B 已合入

## 3. 必读输入
- `WP-08A 的最小调用示例`
- `WP-10A/B 交付报告`
- `Sources/VeneraCore/Services/LANCompanionServer.swift`
- `Sources/VeneraCore/Models/VeneraStoragePaths.swift 的索引解析`
- 总体计划：`docs/MODIFICATION_PLAN.md`

## 4. 建议 worktree 与分支
- Worktree：工作区根目录 `agent-worktrees/WP-10C`
- 分支：`wp/wp-10c-lan`
- 必须基于该任务前置依赖已合入后的最新集成分支，不得基于过期基线。

## 5. 允许写入的文件（Write scope）
- `Sources/VeneraCore/Services/LANCompanionServer.swift`
- `Tests/VeneraCoreTests/LANDownloadSecurityWP10CTests.swift（新建）`
- 交付报告：工作区根目录 `agent-reports/WP-10C.md`（不要提交到生产包）

## 6. 明确禁改范围
- `NetworkClient.swift`
- `WP-10A parser/renderer 内部实现`
- `NetworkClient 的代理和 Cookie 通用逻辑`
- 其他未列入 Write scope 的文件；若确需修改，停止相关部分并提交集成变更请求。

## 7. 按顺序执行的步骤
1. 为源 JS 和索引分别选择预算并调用 WP-08A 接口，不能用一次 Data(contentsOf:) 或完整字符串读取绕过限制。
2. 只允许 http/https，校验重定向后的最终响应大小和非成功状态；不能把 HTML 错误页当插件导入。
3. 补源文件 UTF-8、索引格式、最终 JS parse 失败路径，失败不得留下半安装状态。
4. 保留合法本地源场景；是否拒绝 localhost/私网/回环必须作为产品决策单独列出，不在本任务里静默修改。
5. Host/Origin 检查与 WP-10B token/TTL 集成，确保手机浏览器同源表单仍可工作。
6. 跑 WP-10A/B、WP-08A 和现有索引解析测试，给出 LAN 真机手测步骤。

## 8. 必测场景与输出
- [ ] 源/索引真实字节超限、重定向后超限、404/HTML 错误页。
- [ ] file/ftp 等非白名单 scheme。
- [ ] 合法局域网 URL 与手机上传流程兼容。
- [ ] 失败清理临时文件、token 失效后不再执行下载回调。

## 9. 完成定义（DoD）
- [ ] 下载大小限制不可被 chunked 或重定向绕过。
- [ ] 无可执行插件或索引的失败半安装状态。
- [ ] 私网兼容选择和安全剩余风险在交付报告中明确。
- [ ] `git diff --check` 通过；无越界修改；生产文件、测试文件和报告均位于指定位置。
- [ ] 所有测试都记录精确命令与 PASS / FAIL / NOT_RUN；未运行 Swift/Xcode/tvOS 验证不得声称通过。
- [ ] 使用 COORDINATION.md 的交付模板填写报告，列出提交哈希、接口变化、迁移/回滚影响和剩余风险。
