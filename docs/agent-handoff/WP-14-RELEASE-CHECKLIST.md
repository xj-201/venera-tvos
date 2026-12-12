# WP-14：发布验收清单与报告位置

> 集成负责人使用。未完成本文件不得宣称“发布验收完成”。

## 1. 环境和前置

- [ ] macOS + Xcode 16+。
- [ ] 集成分支包含全部计划发布提交，生产基线、分支名和最终 commit 已记录。
- [ ] 无未合入的 WP-11B 半成品；如未实施隔离，发布说明保留“仅安装可信插件”。
- [ ] 所有执行 agent 的报告在 `agent-reports/`，无未解决 P0/P1。

## 2. 构建与自动测试

```bash
git diff --check
swift test
xcodegen generate
xcodebuild build \
  -project VeneraTV.xcodeproj \
  -scheme VeneraTV \
  -sdk appletvos \
  -configuration Release \
  CODE_SIGNING_ALLOWED=NO
```

在合适 simulator destination 运行新增 scheme 测试。保存完整命令、目的地、日志路径和最终 commit，不只写“CI 绿色”。

- 功能报告：`agent-reports/WP-14-functional.md`
- 性能报告：`agent-reports/WP-14-performance.md`
- 构建证据：`agent-reports/WP-14-build.md`

## 3. 功能回归

| 分组 | 必测行为 | 结果与证据 |
|---|---|---|
| 插件管理 | 导入、启停、排序、删除、重载，不产生旧源残留 | 待填写 |
| 账号 | 密码、Cookie、WebView/localStorage、自动 reLogin | 待填写 |
| 探索与分类 | 多类型探索页、动态分类、随机换一批、排行 | 待填写 |
| 搜索 | 聚合、源开关、筛选、分页、快速修改条件不乱序 | 待填写 |
| 收藏与评论 | 单/多文件夹、收藏状态、评论分页、发送与点赞 | 待填写 |
| 阅读器 | LTR、RTL、双页、Webtoon、缩放、章节跳转、失败重试 | 待填写 |
| 历史 | 立即退出后新进度可见、重启恢复、元数据批量刷新 | 待填写 |
| LAN | 手机上传 JS、Cookie、localStorage；超时、断网、stop、过期 token | 待填写 |
| 焦点与输入 | Tab 返回、详情返回、HUD、快速选择键、jog wheel | 待填写 |
| 前后台和网络 | 前后台切换、Wi-Fi 变化、无永久 loading/焦点锁死 | 待填写 |

## 4. 安全与对抗性验证

- [ ] JS 非有限数、±2⁶³、1e300、循环对象、深度和节点超限不会崩溃。
- [ ] Cookie host-only、Domain、路径边界、无关域与公共后缀测试通过。
- [ ] Promise 永不完成、异步取消、新旧请求乱序不产生泄漏或旧状态覆盖。
- [ ] 超大响应、无 Content-Length 超限、重定向后超限受控。
- [ ] 超大图片、像素溢出和非法 modifyImage 返回错误而非 trap/OOM。
- [ ] LAN 错误 token、过期 token、chunked、重复 Content-Length、慢连接和停止后回调受控。
- [ ] 若实现 WP-11B：跨源 data/settings/account/Cookie/global hook 攻击全部被拒绝，旧数据迁移可回滚。

## 5. 性能验收

至少保留修复前后同一设备、同一数据集的对比：

| 场景 | 指标 | 记录位置 |
|---|---|---|
| 冷启动并加载全部源 | 时间、runtime 数、峰值内存 | `agent-reports/WP-14-performance.md` |
| 200/500 页 Webtoon 快速滚动 | 实际图片 View 数、约束数、CPU、帧率、峰值内存 | 同上 |
| 4K/超长图连续翻页、双页切换 | 解码耗时、峰值内存、jetsam/内存警告 | 同上 |
| 多源聚合搜索 | 总耗时、取消响应时间、各源结果正确性 | 同上 |
| 200 条历史元数据刷新 | 网络并发、总时间、全量落盘次数 | 同上 |
| 反复进入/退出阅读器 50 次 | 稳态内存、任务/continuation 数、旧图串页 | 同上 |

不得仅写“更流畅”或“内存降低很多”，必须附 Instruments 截图/trace 路径或真实计数。

## 6. 发布门槛

- [ ] `swift test` 全部通过，包含各任务新增测试。
- [ ] tvOS Release build 和 CI 均通过。
- [ ] 功能、安全、性能三组验收无未解决 P0/P1。
- [ ] 所有 NOT_RUN 项被发布负责人逐项接受；子 agent 不得默认放过。
- [ ] 旧数据升级和回滚方案已经实际验证。
- [ ] 最终报告标明最终 commit、测试设备、tvOS 版本、日期和剩余风险。
