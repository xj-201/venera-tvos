# 多 Agent 协作与交付规范

## 1. 任务来源与优先级

- 基线提交：`c7f04125b34bbf071db7130e5fc5c1ead5868041`。
- 总体范围见 `docs/MODIFICATION_PLAN.md`；WP-07 及后续重任务以本目录细碎任务卡为准。
- 不新增离线下载、WebDAV、跨源本地书架、全仓依赖升级或主题重构。
- 保留 tvOS 17+、Swift 6、正常 Venera JS 插件兼容协议、代理设置、LAN 助手和三种阅读模式。

## 2. worktree 与写范围

1. 每个任务使用独立 worktree 和 `wp/<id>-...` 分支，不共用编辑目录。
2. 仅修改任务卡的 Write scope；Read scope 和“仅供理解”的文件不构成写权限。
3. 禁止修改 `main`、禁止直接 push `main`、禁止 cherry-pick 他人工件到集成品分支。
4. 若需要范围外的接口，先提交“集成变更请求”：说明接口、调用方、影响文件和回滚方式。
5. 新增测试使用任务专属文件名；不做全仓格式化、不修改无关测试。
6. 分支必须基于前置任务已经合入的最新集成分支，不得基于过期基线实现依赖接口。

## 3. 实现约束

- 先阅读实现和相邻测试，先补能够复现任务的测试，再修改实现。
- 遵循 `Sendable`、actor、`@MainActor`、Swift 6 strict concurrency 与现有错误模型。
- 不新增 `try!`、`fatalError`、随意强解包、无说明的 `@unchecked Sendable` 或无所有权的 Task.detached。
- 不用空 catch / try? 掩盖新增错误；安全失败与授权失败必须可诊断。
- 测试不得访问真实第三方漫画网站；使用内联 JS、mock、fake backend、可控 continuation 或本地 fixture。
- 异步测试用可控完成顺序，不用长 sleep 碰运气。
- 修复必须包含异常、取消、回滚路径，不只覆盖正常路径。

### 已知编译陷阱（本仓库 CI 真实踩过，写代码前先对号入座）

1. `JSValue` **没有** `intValue` / `stringValue` 成员。取值用 `value.toInt32()` / `value.toString()` / `value.toBool()`，字符串用 `ArrayBufferBridge.stringValue(value)`。
2. async 上下文里不能用 `NSLock.lock()` / `unlock()`。改用 `lock.withLock { ... }`。
3. Swift 6：`static var` 会被判为 nonisolated 全局可变状态。确需静态可变状态时用 `nonisolated(unsafe)` + 显式锁保护，或改成 `actor`。
4. `Task {}` / `@Sendable` 闭包里引用 `Self.` 静态成员会让闭包变成非 Sendable；提到文件级常量或显式捕获。
5. `map { foo(x) }` 隐式忽略闭包参数会报错，写 `{ _ in ... }`。
6. `XCTUnwrap` 的 autoclosure 里不能放 `await`，先 `try await` 到局部变量。
7. `Thread.isMainThread` / `Thread.current` 在 async 上下文不可用，用同步 helper 包一层。
8. `private extension` 的成员停在 fileprivate；要测试可见就把函数放进 internal extension。
9. 测试里**不要用无截止的 `signal.wait()` / 裸 continuation**。等待必须有 deadline（轮询可观察状态或 race `Task.sleep`），否则 CI 会挂到 job 超时。
10. 测试夹具里不要在 `queue.sync` 的闭包内再调用任何内部 `queue.sync` 的方法（串行队列自死锁）。
11. 建 `JSContext` 做桥测试时，若依赖 `console.log` 触发 `JSLogDelegate`，必须加载 `Resources/init.js`；裸 `JSContext` 的 `console.log` 走内建实现，委托不会收到。

- Apple 平台不可用时可提交候选改动，但必须标记“待 macOS 验证”，不能称“测试通过”。

## 4. 测试命令

macOS + Xcode 16+：

```bash
swift test
swift test --filter <本任务 XCTest 类名>
xcodegen generate
xcodebuild build \
  -project VeneraTV.xcodeproj \
  -scheme VeneraTV \
  -sdk appletvos \
  -configuration Release \
  CODE_SIGNING_ALLOWED=NO
```

所有环境均可执行且必须执行：

```bash
git diff --check
git status --short
```

不可用命令标 `NOT_RUN` 并记录原因。没有实际输出不得把测试写为 PASS。

## 5. 交叉审查和集成

1. 任务完成后先由另一 agent 只读复审；审查者不修改原 worktree。
2. 复审重点：是否复现原问题、越界、取消/竞态、数据迁移、合法插件兼容、测试是否真实执行。
3. P0/P1 问题交回原实现者修正，复审者不直接覆盖对方文件。
4. 集成负责人最终审查提交哈希和 diff，并合入集成分支；子 agent 不自行合并。
5. 后续依赖任务只有在对应提交已经合入后才能开始；任务“完成自述”不等于接口已经可用。

## 6. 报告输出位置

每份报告写到**工作区根目录**：

```text
agent-reports/<任务号>.md
```

例如 `agent-reports/WP-07A.md`。该目录独立于生产库，不合并到 App，报告文件名保持唯一。

## 7. 报告模板

```markdown
# <任务号> 交付报告

- 状态：DONE / PARTIAL / BLOCKED
- worktree / 分支：
- 基准提交 / 最终提交：

## 实现摘要

## 实际输出文件
| 文件 | 类型（生产/测试/文档/报告） | 说明 |

## 验证
| 命令 | PASS / FAIL / NOT_RUN | 证据或未运行原因 |

## 接口、迁移和回滚
- 公共接口：
- 数据兼容性：
- 回滚方式：

## 范围核对
- Write scope 是否符合：
- git diff --check：

## 剩余风险与后续依赖
```

BLOCKED 时必须写具体阻塞条件、尝试过的路径、最小复现/日志、所需决策、已改文件和是否安全部分合入，不得只写“无法实现”。

## 8. 外派提示词

```text
请实现 docs/agent-handoff/<任务文件名>.md。
先阅读 docs/agent-handoff/COORDINATION.md 和该任务卡的前置输入。
使用任务卡指定的独立 worktree，仅修改 Write scope。
先补复现测试，再实现；完成后按模板把报告写到工作区根目录 agent-reports/<任务号>.md。
遇到跨范围接口时停止并提交集成变更请求，不要自行扩大范围。
不要声称执行了当前环境不支持的 Swift/Xcode/tvOS 测试。
```
