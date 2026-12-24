# WP-08B：PixelImageBuffer 与 ModifyImage 安全

> 这是一张可直接交给独立 agent 的任务卡。先阅读 [COORDINATION.md](../agent-handoff/COORDINATION.md)，不要依赖聊天上下文。

## 1. 任务目标
消除图片尺寸溢出、无界像素分配、非法 modifyImage 静默成功及并发内存峰值。

## 2. 前置条件/依赖
- WP-01 已合入；不依赖 WP-08A 的网络实现

## 3. 必读输入
- `Sources/VeneraCore/JSBridge/ImageManipulationBridge.swift`
- `Tests/VeneraCoreTests/HTMLAndCryptoBridgeTests.swift`
- `Sources/VeneraCore/JSBridge/JSBridgeProtocols.swift 中的运行环境配置`
- 总体计划：`docs/MODIFICATION_PLAN.md`

## 4. 建议 worktree 与分支
- Worktree：工作区根目录 `agent-worktrees/WP-08B`
- 分支：`wp/wp-08b-pixelimagebuffer-modifyimage`
- 必须基于该任务前置依赖已合入后的最新集成分支，不得基于过期基线。

## 5. 允许写入的文件（Write scope）
- `Sources/VeneraCore/JSBridge/ImageManipulationBridge.swift`
- `Tests/VeneraCoreTests/ImageManipulationSafetyWP08BTests.swift（新建）`
- 交付报告：工作区根目录 `agent-reports/WP-08B.md`（不要提交到生产包）

## 6. 明确禁改范围
- `NetworkClient.swift`
- `ImageCacheService.swift`
- `JSEngine.swift`
- 其他未列入 Write scope 的文件；若确需修改，停止相关部分并提交集成变更请求。

## 7. 按顺序执行的步骤
1. 为 PixelImageBuffer 所有宽高乘法、坐标加法和内存分配加入溢出检查及统一像素预算。
2. 在 CGImage 完整解码前读取属性并拒绝超限输入，覆盖压缩较小但尺寸巨大的图片。
3. 限制 modifyImage 并发数；写清同步等待、取消与资源释放方式，避免创建无界 VM/RGBA 副本。
4. 非法 modifyImage 返回对象或不存在 key 必须显式失败，不能回退 key 0 输出原图 PNG。
5. 仅在确有像素修改输出时进行 PNG 编码，记录必须保留 PNG 的兼容情况。
6. 把独立硬编码 appVersion 改为复用 JSRuntimeEnvironment 的实际配置，避免版本不一致。

## 8. 必测场景与输出
- [ ] 宽高为 0、负数、Int 边界、乘法溢出。
- [ ] 超预算尺寸、合法边界尺寸。
- [ ] copyRange、rotate、fill 的加法/乘法溢出。
- [ ] 非法 modifyImage 返回值不得输出成功图像。
- [ ] 并发上限与自定义 appVersion。

## 9. 完成定义（DoD）
- [ ] 恶意尺寸和像素炸弹返回错误而非 trap/OOM。
- [ ] 正常 copy/rotate/fill 与合法 modifyImage 行为不变。
- [ ] 没有新增不受控 detached Task 或 @unchecked Sendable。
- [ ] `git diff --check` 通过；无越界修改；生产文件、测试文件和报告均位于指定位置。
- [ ] 所有测试都记录精确命令与 PASS / FAIL / NOT_RUN；未运行 Swift/Xcode/tvOS 验证不得声称通过。
- [ ] 使用 COORDINATION.md 的交付模板填写报告，列出提交哈希、接口变化、迁移/回滚影响和剩余风险。
