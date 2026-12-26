# 测试与验证说明（Venera tvOS）

> 适用基线：`72c1dfb`（tag `v1.0.0-pre.20261213.2`）
> 本文件由 WP-13 新建。**所有未经实际执行的结论一律标 NOT_RUN，不得写成 PASS。**

---

## 0. 先读这一段

这套仓库的测试证据规则：

> **任何编译/测试/构建结论都必须来自实际执行（本地 macOS 或 GitHub macOS CI 均可，也可来自真机）。
> 静态推演不能代替实际执行结果。**

写 PASS 的项必须附可复核的执行记录：执行的命令 + 关键输出（例如 `Executed N tests, with M failures`）或日志文件/路径；没有执行记录、或当前环境无法执行的，一律标 `NOT_RUN` 并写明原因。

WP-13 执行时的环境事实（Linux，无 Swift 工具链，可复现核对；仅作为历史记录）：

```text
$ for t in xcodegen swift swiftc xcodebuild; do printf "%s: " "$t"; command -v "$t" || echo "(none)"; done
xcodegen: (none)
swift: (none)
swiftc: (none)
xcodebuild: (none)
```

---

## 1. 测试分层

| 层 | 位置 | 跑在哪 | 能覆盖什么 | 覆盖不了什么 |
|---|---|---|---|---|
| **L1 Core 单元测试** | `Tests/VeneraCoreTests/`（31 个文件，35 个 `XCTestCase`，279 个 `func test`） | macOS `swift test`（CI: `Swift Test (VeneraCore)`） | `VeneraCore` 全部纯逻辑：模型、JSBridge 契约、Cookie 作用域、网络限额、LAN 解析/渲染/下载安全、阅读器窗口策略、ViewModel 生成 | 任何 SwiftUI/UIKit 视图行为；`Sources/VeneraTVApp` 里的代码 |
| **L2 App 层单元测试** | `Tests/VeneraTVAppTests/`（1 个文件，15 个 `func test`） | tvOS Simulator `xcodebuild test`（CI: `tvOS Simulator Tests (App layer)`，`workflow_dispatch` 门控） | `Sources/VeneraTVApp` 里可脱离视图层测试的纯计算：`TVLayout` 的网格宽度/间距/行切片/列表身份去重 | 复用池、焦点引擎真实行为、手势、内存 |
| **L3 tvOS 未签名 Release 构建** | — | macOS `xcodebuild build -sdk appletvos`（CI: `Build Unsigned tvOS IPA`） | `Sources/VeneraTVApp` 在 appletvos SDK + Swift 6 严格并发下**能否编译**，`init.js` 是否进 bundle | 运行期行为 |
| **L4 真机验收** | `docs/agent-handoff/WP-14-RELEASE-CHECKLIST.md`、`docs/review/` 的 WP-14-D1/D2 指令 | Apple TV 4K + Siri Remote + 真机 Instruments | 焦点、手势、内存、解码、LAN 联调、性能 | 自动化回归（人工逐项） |

**计数口径（CI-01-D 规则）**：报告必须同时写「focused N + 全量 M」，不得只写一个数。
L1 的 279 是**静态计数**（`grep -cE '^\s*func test'` 的结果），**不是**实际执行数字；
L1 的实跑数字以实际执行日志（本地或 CI 的 `Executed N tests, with M failures` 行）为准。L2 的 15 同样是静态计数，
**从未执行过**。35 个 `XCTestCase` 同样是静态声明行计数，其中 2 个是 `#else` 条件编译分支里的
同名占位类（`JSEngineCancellationCoreTests.swift`、`ViewModelGenerationTests.swift`），
Apple 平台实际编译 33 个测试类。

---

## 2. 怎么跑

### 2.1 L1 Core 单元测试（macOS）

```bash
# 全量
swift test

# 单类聚焦（CI 的 focused_filters 走这条路）
swift test --filter ReaderWindowPolicyWP09ATests
```

`JSEngine.resolveInitScript` 会自动从仓库根解析 `Resources/init.js`，所以 `swift test` 不需要额外准备。

### 2.2 L2 App 层单元测试（macOS + Xcode 16+，tvOS Simulator）

App 层测试是 **XcodeGen 生成的 hosted unit-test bundle**，不是 SwiftPM target：

```bash
xcodegen generate

xcodebuild test \
  -project VeneraTV.xcodeproj \
  -scheme VeneraTV \
  -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation)' \
  CODE_SIGNING_ALLOWED=NO
```

**为什么不能进 `Package.swift`**：`Sources/VeneraTVApp` 不在 SwiftPM package 内
（`Package.swift` 只声明 `VeneraCore` 与 `VeneraCoreTests`）。给 `Package.swift` 加一个
依赖 app module 的 `.testTarget` 会让 `swift test` 去编译一个看不见 `VeneraTV` 的目标，
**直接把现有 `Swift Test (VeneraCore)` job 搞挂**。因此 `Package.swift` 保持不动。

**为什么必须是 hosted（host = `VeneraTV.app`）**：`@testable import VeneraTV` 需要
`BUNDLE_LOADER`/`TEST_HOST`。副作用是运行时会拉起 App，`AppViewModel.initialize()`
会做本地文件扫描与缓存清理（**不访问公网**），这不影响断言结果。

### 2.3 只验证配置是否自洽（本机可做）

```bash
python3 -c "import yaml; d=yaml.safe_load(open('project.yml')); print(d['targets']['VeneraTV']['scheme']['testTargets'])"
python3 -c "import yaml; d=yaml.safe_load(open('.github/workflows/build-tvos.yml')); print(list(d['jobs']))"
```

这类检查只能证明 **YAML 语法与字段结构正确**，不能证明 XcodeGen 能生成工程、不能证明能编译。

---

## 3. CI 覆盖矩阵

| Profile | 内容 | Workflow / Job | 当前状态 |
|---|---|---|---|
| `core` | macOS `swift test`（可选 focused + 全量） | `build-tvos.yml` → `Swift Test (VeneraCore)`；`ci-agent.yml` → `core` | 已存在，**本次未削弱**。WP-13 未跑过该 job，最新实跑结论以实际执行记录（本地或 CI）为准 |
| `build` | XcodeGen + tvOS 未签名 Release + 校验 `init.js` + 上传 IPA | `build-tvos.yml` → `Build Unsigned tvOS IPA`；`ci-agent.yml` → `build` | 已存在，**本次未削弱** |
| `simulator` | tvOS Simulator `xcodebuild test`（`VeneraTVAppTests`） | `build-tvos.yml` → `tvOS Simulator Tests (App layer)`（**新增**，仅 `workflow_dispatch`） | **NOT_RUN** —— job 从未执行过 |
| `ui_smoke` | Simulator 焦点/阅读器 UI smoke | 无 | **NOT_RUN** —— 仓库里**不存在**任何 UI 测试（无 XCUITest target、无 `*UITests` 目录） |
| `release` | 所有已具备的必要检查 | 集成 PR / 发布前 | **NOT_RUN** |

### 3.1 `blocked-target` job 的语义变化（WP-13）

改动前：`ci-agent.yml` 的 `blocked-target` job **无条件 `exit 1`**，只输出
`BLOCKED_TEST_TARGET_MISSING`。它不读 `project.yml`，也不看测试目标是否存在——
**所以只改 `testTargets` 根本解不掉 BLOCKED。**

改动后：该 job 先核实三件事，全部成立才通过：

1. `targets.VeneraTV.scheme.testTargets` 非空且不是 `[]`；
2. 列表里的每个目标在 `targets` 下有定义；
3. `Tests/VeneraTVAppTests/` 存在且至少含 1 个 `.swift` 文件。

第 3 条专门防「只写一个指向不存在目录的目标」——那样会把
`BLOCKED_TEST_TARGET_MISSING` 换成编译失败，**更糟**。

**关键边界**：这个 job 跑在 `ubuntu-latest` 上，**不执行任何 tvOS 测试**。
它通过只代表「目标存在、不再 BLOCKED」，**不代表 simulator/ui_smoke 已运行**。
job 内已显式往 `$GITHUB_STEP_SUMMARY` 写入这段说明，防止下游误读成 PASS。

本地已做的验证（**配置级，不是 CI**）：把该 job 的 `run` 脚本原样抽出执行，
5 个失败分支全部正确触发、正向路径通过。详见 `agent-reports/WP-13.md`。

---

## 4. NOT_RUN 与已知限制（全量清单）

> 本节按指令 §4.2 逐条登记，**不合并、不省略**。

### 4.1 环境导致的 NOT_RUN（全局）

| 项 | 状态 | 原因 |
|---|---|---|
| `swift test`（全量 279） | **NOT_RUN** | 本机 Linux 无 `swift`/`swiftc`；`VeneraCore` 依赖 Apple JavaScriptCore |
| `xcodegen generate` | **NOT_RUN** | 无 xcodegen、无 Xcode |
| `xcodebuild build -sdk appletvos` | **NOT_RUN** | 无 macOS / tvOS SDK |
| `xcodebuild test`（`VeneraTVAppTests`，15 条） | **NOT_RUN** | 同上；且 CI job 未执行过 |
| 真机 tvOS 验收 | **NOT_RUN** | 无 Apple 设备 |

### 4.2 跨任务已知限制（逐条）

| 来源 | 内容 | 状态 |
|---|---|---|
| **WP-07B** | 取消粒度：`SendMessageBridge`/聚合搜索走 transport 级 `cancelAll(transportID:)`，会取消该 transport 上**全部**在途 JS HTTP Task，而非按单次 evaluate 精细分组，可能误伤并发请求 | 已登记，未修 |
| **WP-08A** | ① 无 typed 错误字段：`JSHTTPResponse.error` 是 `String?`，JS 侧只能靠子串 `VENERA_RESPONSE_LIMIT_EXCEEDED` 识别超限；typed `AppError.responseTooLarge` 仅 Swift `fetchData` 调用侧可见 | 已登记，未修 |
| **WP-08A** | ② Linux / `FoundationNetworking` 分支**非有界读取**：`session.data(for:)` 先完整读入 `Data` 再校验上限，超限会抛 typed 错误但**无中途取消**。不在 Apple 构建路径上 | 已登记，未修 |
| **WP-10C** | 私网 / 回环地址仍允许：只做 `http`/`https` scheme 白名单，不做 host/IP 判定，`192.168.x.x`、`10.x.x.x`、`127.0.0.1`、`169.254.x.x` 均可作为安装/索引目标（私网 SSRF 面） | 产品决策保留，未修 |
| **WP-10A** | chunked 线长按**编码后**长度判 413（P2）：chunk 元数据也计入线上字节，理论上比纯 body 上限更早触发 | 已登记，未修 |
| **WP-09A** | 两条 P2：① `syncSlotStates` 只遍历活跃范围，远离窗口的 `.failed` 页滚回时可能短暂显示 loading 而非错误文案；② `widthVersion` 用 0.5pt 阈值（原 ratio 差 0.001），极小列宽变化不再触发全章重算 | 已登记，未修 |
| **WP-09B** | 真机 10 条待验收（见 `docs/review/2026-12-13_1455_product-owner_WP-14-D2_条漫窗口化真机验收_工作指令.md`）；池对账 / 防串页 / 失败态保持**零自动化覆盖**；P3-6（图片任务回调先清注册表再判取消，旧任务可覆盖新任务）、P3-7（`columnWidth` 可能大于 `bounds.width`） | 全部未修，真机 NOT_RUN |
| **TL-07（协调人指派）** | `ReaderWindowPolicy.imageRetentionRange(centerIndex:count:)` 把 `center` clamp 到 `count-1` 后计算 `center + retainAfterCenter`，在 `count` 接近 `Int.max` 时**溢出 trap**。文件头「All functions are total … nothing traps」的声称**过度** | 仅登记，**不改代码**（修它要动 WP-09A 冻结函数） |

#### TL-07 详情（供后续立项）

- 位置：`Sources/VeneraCore/ViewModels/ReaderWindowPolicy.swift:79-86`
  （`imageRetentionRange` 的 `upper: min(count - 1, center + retainAfterCenter)`）。
- 触发条件：`count` 接近 `Int.max` 时，`center` 被 `clampCenterIndex` 夹到 `count-1`，
  再加 `retainAfterCenter`（5）即溢出。
- 传播范围：`prefetchRange`、`shouldPrefetch`、`materializationRange` 都经由它，
  因此同样继承该溢出面。`materializationRange` 自身的 `extraMargin` 维度已用
  `addingReportingOverflow` 做了安全处理，但 `count` 维度没有。
- 实际风险：低。调用方传入的是真实章节页数（几十到几百），离 `Int.max` 极远。
- 现状：`materializationRange` 的文档注释已如实写明「`count` 维度不安全」，
  但 `ReaderWindowPolicy` 文件头的「nothing traps」**仍然过度**，与代码不一致。
- 建议：单独立项，给 `imageRetentionRange` 加 `addingReportingOverflow` 保护，
  并同步修正文件头措辞。**不在 WP-13 范围**（WP-13 禁改 `Sources/`）。

### 4.3 WP-13 自身产生的 NOT_RUN

| 项 | 状态 | 原因 |
|---|---|---|
| `VeneraTVAppTests` 能否编译 | **NOT_RUN** | 本机无 Swift/Xcode；需在 macOS（本地 Xcode 或 `tvOS Simulator Tests` job）首次运行 |
| `TVLayout` 的 15 个 `func test` 是否全绿 | **NOT_RUN** | 同上 |
| `blocked-target` 新逻辑在 GitHub Actions 上的真实行为 | **NOT_RUN**（仅本地 shell 模拟） | 本机无 Actions runner；本地用同一份 `run` 脚本验证了 5 个失败分支 + 正向路径 |
| `xcodegen generate` 能否接受新的 `project.yml` | **NOT_RUN** | 本机无 xcodegen；只做了 YAML 语法与结构校验 |
| WP-13 的 CI run | **无 run** | 未 push、未触发 CI（指令禁止 push 触发） |

### 4.4 PR #16 交互改动验证与真机手测清单

> 云编译证据（GitHub Actions `Build tvOS App`，commit `d1711fe`）：
> run `51903480028`（https://github.com/xj-201/venera-tvos/actions/runs/51903480028）
> - L1 `Swift Test (VeneraCore)`：**PASS**，`Executed 304 tests, with 0 failures`
> - L3 `Build Unsigned tvOS IPA`：**PASS**，生成 `VeneraTV_unsigned.ipa`
> - L2 `tvOS Simulator Tests (App layer)`：**NOT_RUN**（PR 事件跳过，仅 `workflow_dispatch` 运行）
> - L4 真机验收：**PASS**（2026-12-26，Apple TV 4K + Siri Remote，仓库所有者确认全部手测项通过；具体 tvOS 版本/构建号未记录）

```bash
# L1 Core 单测（至少覆盖新增的圆环/预览级联断言）
swift build --disable-sandbox
swift test --disable-sandbox --filter Wave4CachePerSourceAndPreviewTests
swift test --disable-sandbox --filter ReaderPreferencesAndMetricsTests

# L3 tvOS App 编译
xcodegen generate
xcodebuild -project VeneraTV.xcodeproj -scheme VeneraTV -configuration Debug \
  -sdk appletvos CODE_SIGNING_ALLOWED=NO build
```

真机手测项（Apple TV 4K + Siri Remote，2026-12-26 全部通过）：

- [x] 分页/条漫单击 select 立即翻页，连续快速翻页不会误触发缩放。
- [x] 长按 select 0.5s 进入/退出缩放；放大态方向键与滑动可平移、单击无动作，Menu/返回取消放大。
- [x] 按住 select 长按计时中按 Menu/返回取消放大：计时器不会重入缩放，松开 select 不会翻页（分页与条漫）。
- [x] 失败页单击 select 重试该页；长按 select 仍触发缩放（该边缘场景可接受）。
- [x] 章评界面：单击 Play/Pause 聚焦评论输入框，返回键直接关闭评论；回车不再提交，仅发送按钮提交。
- [x] 滚轮调节态：一次完整上下滑动最多调整 1 档；select/返回退出后焦点回到胶囊（覆盖层关闭动画结束后的焦点恢复竞态正常）。
- [x] 关闭圆环手势：时间线预览开关同步关闭、隐藏，进行中的预览被取消；重新开启圆环不会自动恢复预览。
- [x] 最后一页（分页与条漫）：底部不再显示下一页滑动箭头。
- [x] 双页右左版面下手动覆盖翻页方向：页码「2-1」与箭头方向组合符合“版面顺序 vs 手势方向”的预期。
- [x] 设置页仅移动焦点即切换当前编辑源，行集合稳定不抖动。
- [x] 书架悬浮侧栏圆角/内缩布局及焦点正常；启动页 `SplashView` 动画正常并按时淡出。

---

## 5. 本目标能覆盖什么、不能覆盖什么

`VeneraTVAppTests` 覆盖的是 `TVLayout` 的**纯数值与分块语义**：

- 可用内容宽度扣掉 overscan 与内边距后为正、且等于文档值 1644pt；
- 列间距随列数单调不增，越界列数被钳制到 4...7；
- 任意允许列数下整行宽度不超可用宽度（防右边界溢出）；
- 卡片宽度为正、随列数递减，默认 5 列为 303pt；
- 行切片不丢元素、不重排、不产生尾部空行、`id == rowIndex`；
- 重复 `uniqueID` 的漫画拿到不同 `id`（防 `LazyVGrid` 跳槽）。

**明确不覆盖**（这些只能靠真机 / WP-14）：

- 条漫复用池的绑定与回收（`syncMaterializedWindow`、`recycleSlot`）；
- 「旧图不串页」三重守卫、失败页滑回是否退化为 loading；
- 焦点引擎真实跳转、快速滑动的 focus escape；
- Siri Remote 手势、jog wheel、play/pause；
- 4K/超长图解码内存、Instruments 指标；
- LAN 手机端联调。

> **CI 全绿 ≠ 窗口化成立，也 ≠ 焦点正确。** 这一点在 `docs/review/` 的 WP-14-D2 指令里
> 是明确写死的判断口径，不要在发布说明里模糊掉。

---

## 6. 发布说明必须保留的提示

WP-11B（插件运行时隔离/迁移）**未完成**。按 `docs/MODIFICATION_PLAN.md` WP-14 门槛 #3：

> **发布说明必须保留「仅安装可信插件」提示。**

措辞（发布说明照抄）：

> **安全提示：请仅安装来自可信来源的漫画源插件（`.js`）。**
> 本版本尚未完成插件运行时隔离，插件与 App 共享 JavaScript 运行时与本地存储。
> 安装来路不明的插件可能导致你的 Cookie、账号会话或本地数据被读取或篡改。
> 只安装你信任的、来源可核实的插件。

另见 §4.2 的 WP-10C 项：私网 / 回环地址仍允许作为源安装目标，
这是有意的产品选择（局域网自建源需要它），但同样要求用户只装可信来源。

---

## 7. 相关文件

- 发布验收清单：[WP-14-RELEASE-CHECKLIST.md](agent-handoff/WP-14-RELEASE-CHECKLIST.md)
- 架构说明：[ARCHITECTURE.md](ARCHITECTURE.md)
- 插件兼容性：[SOURCE_COMPATIBILITY.md](SOURCE_COMPATIBILITY.md)
- 改造计划（WP-13 条目）：[MODIFICATION_PLAN.md](MODIFICATION_PLAN.md)
