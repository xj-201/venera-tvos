# CI-01-B 五类失败样本 —— 可执行派发手册

> 状态：**五类样本已全部跑出真实 run**（2026-12-14）。结果见 §6 与**附录 A**。
> 原阻塞（`ci/ci-01-shadow` 不在 `ci-agent.yml` 第 65 行白名单）已按 §0 的方案解除：
> 分支改用 `wp/ci01b-*` 前缀，**门禁文件零改动**。
>
> **唯一未落实的期望是样本 5**：真实 run 给出的是 `cancelled → STALE`，
> **`timed_out → TIMEOUT` 分支仍然只有单元测试覆盖，没有真实 run 证据**（见 §5.2 与附录 A.5）。

## 0. 前置条件

```bash
# 1. 工作树在沙箱分支上，且该分支已 push 到 origin
git -C <worktree> status -sb          # 应显示 ## <branch>...origin/<branch>
gh auth status                        # 需要 repo + workflow 权限

# 2. ci-agent.yml 必须在默认分支 main 上存在（已满足：main 上的 blob 与工作树一致）
git show origin/main:.github/workflows/ci-agent.yml | sha256sum
sha256sum .github/workflows/ci-agent.yml
# 实测两个哈希一致：a37ecd232757fd3eb4754c8914e00415b9e17ee734c7c1b473c6df01d091c9ab

# 3. 确认目标分支在白名单里（这是当前唯一阻塞）
python3 ci/shadow-samples/local_checks.py   # 看 A 组输出
```

**白名单正则**（`ci-agent.yml:65`）：

```bash
echo "$branches" | grep -Eq '^(origin/(main|integration/|wp/))'
```

允许：`origin/main`、`origin/integration/*`、`origin/wp/*`。
`origin/ci/*` **全部被拒绝**。所以样本分支必须命名成 `wp/ci01b-*`（或直接在 `main`/`integration/*` 上跑）。

## 1. 准备样本提交（每个样本一个 SHA）

五个样本**各需一个独立的 SHA**，因为 `ci-agent.yml` 的 `manifest_path` 与 `task_id` 必须一一对应，且 collector 按 SHA 归档。

```bash
cd <worktree>
# 样本 1：编译失败
cp ci/shadow-samples/Tests_CI01BCompileFailureTests.swift \
   Tests/VeneraCoreTests/CI01BCompileFailureTests.swift
git add Tests/VeneraCoreTests/CI01BCompileFailureTests.swift
git -c user.name="ci-01-b" -c user.email="ci-01-b@example.com" \
    commit -m "ci(CI-01-B): 样本1 编译失败（故意类型错误，禁止合入）"
git push origin HEAD:wp/ci01b-s1-compile-fail
git rev-parse HEAD          # <- 记下 S1_SHA

# 样本 2：单测失败（先回退样本 1）
git revert --no-edit HEAD
cp ci/shadow-samples/Tests_CI01BFailingTests.swift \
   Tests/VeneraCoreTests/CI01BFailingTests.swift
git add Tests/VeneraCoreTests/CI01BFailingTests.swift
git -c user.name="ci-01-b" -c user.email="ci-01-b@example.com" \
    commit -m "ci(CI-01-B): 样本2 断言必失败（禁止合入）"
git push origin HEAD:wp/ci01b-s2-test-fail
git rev-parse HEAD          # <- S2_SHA

# 样本 3：无效 manifest（只加 manifest，不改代码）
mkdir -p ci/requests
cp ci/shadow-samples/CI01B-S3-invalid-manifest.json ci/requests/CI01B-S3.json
git add ci/requests/CI01B-S3.json
git -c user.name="ci-01-b" -c user.email="ci-01-b@example.com" \
    commit -m "ci(CI-01-B): 样本3 manifest 含未知字段（禁止合入）"
git push origin HEAD:wp/ci01b-s3-invalid-manifest
git rev-parse HEAD          # <- S3_SHA

# 样本 5：超时（21 分钟 sleep，超过 core job 的 timeout-minutes: 20）
git revert --no-edit HEAD   # 撤掉样本3 的 manifest
cp ci/shadow-samples/Tests_CI01BTimeoutTests.swift \
   Tests/VeneraCoreTests/CI01BTimeoutTests.swift
git add Tests/VeneraCoreTests/CI01BTimeoutTests.swift
git -c user.name="ci-01-b" -c user.email="ci-01-b@example.com" \
    commit -m "ci(CI-01-B): 样本5 超时（禁止合入）"
git push origin HEAD:wp/ci01b-s5-timeout
git rev-parse HEAD          # <- S5_SHA
```

样本 4 不需要提交（它测的就是「派发被拒」），见 §3。

## 2. 派发命令（gh workflow run）

`ci-agent.yml` 的 inputs：`task_id`（必填）、`target_sha`（必填）、`manifest_path`（必填，默认 `ci/requests/WP-10A.json`）、`attempt`（可选，默认 1）。

```bash
dispatch() {
  local branch="$1" task="$2" sha="$3" manifest="$4" attempt="${5:-1}"
  gh workflow run ci-agent.yml \
    --ref "$branch" \
    -f task_id="$task" \
    -f target_sha="$sha" \
    -f manifest_path="$manifest" \
    -f attempt="$attempt"
  sleep 8
  gh run list --workflow=ci-agent.yml --branch="$branch" --limit 1 \
    --json databaseId,headSha,status,conclusion,event
}

# 样本 1 —— 期望 FAILED
dispatch wp/ci01b-s1-compile-fail CI01B-S1 "$S1_SHA" ci/requests/CI01B-S1.json

# 样本 2 —— 期望 FAILED
dispatch wp/ci01b-s2-test-fail CI01B-S2 "$S2_SHA" ci/requests/CI01B-S2.json

# 样本 3 —— 期望 NEEDS_REQUEST_FIX
dispatch wp/ci01b-s3-invalid-manifest CI01B-S3 "$S3_SHA" ci/requests/CI01B-S3.json

# 样本 5 —— 期望 TIMEOUT（但见报告 §4，实际很可能不是 TIMEOUT）
dispatch wp/ci01b-s5-timeout CI01B-S5 "$S5_SHA" ci/requests/CI01B-S5.json
```

**注意**：`--ref` 决定用哪个分支的 workflow 文件；`target_sha` 决定被测代码。
本仓库里两者都在白名单外的分支上会先被 validate 拒，所以 `--ref` 也要用白名单内分支名。

## 3. 样本 4：派发失败（不需要真实 macOS run）

三种形态，全部在 **ubuntu-latest 的 validate job** 里被拒，**不消耗 macOS 额度**：

### 4a. SHA 不在允许分支上（当前 CI-01-B 的真实处境）

```bash
gh workflow run ci-agent.yml --ref wp/ci01b-s4-dispatch-fail \
  -f task_id=CI01B-S4 -f target_sha="$S1_SHA" -f manifest_path=ci/requests/CI01B-S1.json
```

期望：validate job 的「Verify SHA belongs to an allowed branch」步骤 `exit 1`，
run 结论 `failure`，collect job 写出 `NEEDS_REQUEST_FIX`。

**本地已实测**（真实执行 validate_request.py --check-git）：
- 不存在 SHA → `NEEDS_REQUEST_FIX`：提交不在本地仓库中
- 39 位 SHA → `NEEDS_REQUEST_FIX`：target_sha 必须是 40 位小写十六进制
- 大写 SHA → `NEEDS_REQUEST_FIX`：同上
- 未推送的本地提交 → `NEEDS_REQUEST_FIX`：SHA 不在任何远程分支上

### 4b. 40 位格式合法但仓库里不存在的 SHA

```bash
gh workflow run ci-agent.yml --ref wp/ci01b-s4-dispatch-fail \
  -f task_id=CI01B-S4 -f target_sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  -f manifest_path=ci/requests/CI01B-S1.json
```

期望：checkout 步骤直接失败（`actions/checkout` 找不到 ref）→ validate `failure` → `NEEDS_REQUEST_FIX`。

### 4c. 分支未推送（`--ref` 不存在）

```bash
gh workflow run ci-agent.yml --ref wp/ci01b-does-not-exist \
  -f task_id=CI01B-S4 -f target_sha="$S1_SHA" -f manifest_path=ci/requests/CI01B-S1.json
```

期望：**gh 直接报错，workflow 根本不启动**，没有 run id。
这是「派发被拒」而非 `NEEDS_REQUEST_FIX`，collector 无从收集。

## 4. 收集（collector 真实执行）

```bash
python3 scripts/ci/collect_results.py \
  --run-id <RUN_ID> \
  --task-id CI01B-S1 \
  --sha "$S1_SHA" \
  --attempt 1 \
  --manifest ci/requests/CI01B-S1.json \
  --print-reply
```

产出：`agent-reports/ci/CI01B-S1/<short-sha>/attempt-1/{result.json,report.md,logs/}`

## 5. D-C7 实测：cancelled → STALE / timed_out → TIMEOUT

### 5a. cancelled → STALE（可控，推荐先做）

```bash
# 派一个会跑几分钟的 run（样本 5 的 21 分钟 sleep 最合适）
dispatch wp/ci01b-s5-timeout CI01B-S5 "$S5_SHA" ci/requests/CI01B-S5.json
RUN_ID=<上一步的 run id>

# 等 core job 真的跑起来（不是 queued）再取消
gh run view "$RUN_ID" --json jobs --jq '.jobs[] | {name,status}'

gh run cancel "$RUN_ID"
gh run watch "$RUN_ID" || true      # exit 1 是 TLS 抖动，不代表失败

python3 scripts/ci/collect_results.py --run-id "$RUN_ID" --task-id CI01B-S5 \
  --sha "$S5_SHA" --attempt 1 --manifest ci/requests/CI01B-S5.json --print-reply
```

期望：run 的 `conclusion = cancelled` → `classify()` 第 156–157 行 → **STALE**。

**本地已实测**（真实导入 classify()）：`conclusion=cancelled` → `STALE`，phase=`core`，notes=`运行被取消：可能已有新 SHA 取代该请求`。

### 5b. timed_out → TIMEOUT（**可能拿不到**）

```bash
# 同上，但**不要取消**，让 core job 自然超过 timeout-minutes: 20
python3 scripts/ci/collect_results.py --run-id "$RUN_ID" --task-id CI01B-S5 \
  --sha "$S5_SHA" --attempt 1 --manifest ci/requests/CI01B-S5.json --print-reply
```

**关键风险（本单重要发现）**：GitHub 对「job 超过 `timeout-minutes`」的行为是
**job 结论记为 `cancelled`、run 结论也是 `cancelled`**，而不是 `timed_out`。
实测证据：
- 公开仓库 `rust-lang/rust`、`python/cpython`、`pytorch/pytorch`、`tensorflow/tensorflow` 等
  用 `gh api "repos/<repo>/actions/runs?status=timed_out"` 查询，`total_count` 全部为 **0**；
  而 `status=cancelled` 动辄 2000+。
- 扫描 12 个真实 `cancelled` run 的 jobs，**没有一个** job 的 conclusion 是 `timed_out`。
- 抽样 `pytorch/pytorch` run 49089290591（run conclusion = `cancelled`），
  job 结论分布 = `{"cancelled":1,"skipped":1,"success":3}`。

所以 `classify()` 第 158–159 行的 `timed_out → TIMEOUT` 分支在「job 超时」场景下**大概率不可达**，
实际会落到第 156–157 行的 `cancelled → STALE`。

要真正触发 `run conclusion = timed_out`，需要 **workflow 级超时**或 GitHub 侧的特殊终止，
不是 job 的 `timeout-minutes`。**这一点必须在报告里如实标注为「分支存在但可达性未证实」。**

## 6. 期望 vs 实际 速查

| 样本 | 期望状态 | 判定依据（collect_results.py） | 真实 run |
|---|---|---|---|
| 1 编译失败 | FAILED | `classify()`：failed_jobs 非空、非 prepare 阶段 | ✅ **FAILED**（run 49212780572） |
| 2 单测失败 | FAILED | 同上；`extract()` 提取用例名 | ✅ **FAILED** + 用例名提取正确（run 49213015543） |
| 3 无效 manifest | NEEDS_REQUEST_FIX | `classify()`：失败 job 属 prepare 阶段 | ✅ **NEEDS_REQUEST_FIX**（run 49213102969，CI-01-A 合并后重跑） |
| 4 派发失败 | 派发被拒 / NEEDS_REQUEST_FIX | 4c 无 run；4a/4b → prepare 阶段 | ✅ **4a/4b NEEDS_REQUEST_FIX**（49213248068 / 49213285333）；**4c gh 422 无 run** |
| 5 超时 | TIMEOUT | `classify()` 的 `timed_out` 分支 | ⚠️ **实得 STALE**（run 49213066604，conclusion=cancelled）。**TIMEOUT 分支只有单元测试覆盖** |
| D-C7 取消 | STALE | `classify()` 的 `cancelled` 分支 | ✅ **STALE**（同一 run 49213066604 即真实 cancelled 场景） |
---

## 附录 A：真实 run 结果（2026-12-14 实测，可复核）

分支前缀改造（原阻塞已解除，**门禁文件零改动**）：

```bash
cd agent-worktrees/CI-01-B
git fetch origin
git switch -c wp/ci01b-shadow origin/main   # 基座 4094ee7（含 CI-01-A 门禁加固）
git cherry-pick 43348b2                     # 材料提交
git push -u origin wp/ci01b-shadow
```

### A.1 按样本拆分的分支与 SHA

| 分支 | SHA | 内容 |
|---|---|---|
| `wp/ci01b-shadow` | `54ed52a` | 材料 + 样本 5 代码 + local_checks 对齐（tip） |
| `wp/ci01b-s1-compile-fail` | `b532547` | 样本 1（故意类型错误） |
| `wp/ci01b-s2-test-fail` | `fe099a5` | 样本 1 已 revert + 样本 2 |
| `wp/ci01b-s3-invalid-manifest` | `ef0efa9` | 材料提交本身（含 S3 畸形 manifest） |
| `wp/ci01b-s5-timeout` | `30037e4` | 样本 2 已 revert + 样本 5（21 分钟 sleep） |

### A.2 真实 run 台账

| run id | 分支 | task | 测试 SHA | run 结论 | collector |
|---|---|---|---|---|---|
| 49212780572 | wp/ci01b-s1-compile-fail | CI01B-S1 | b532547 | failure | **FAILED** |
| 49213015543 | wp/ci01b-s2-test-fail | CI01B-S2 | fe099a5 | failure | **FAILED** |
| 49213102969 | wp/ci01b-s3-invalid-manifest | CI01B-S3 | ef0efa9 | failure | **NEEDS_REQUEST_FIX** |
| 49213248068 | wp/ci01b-shadow | CI01B-S4a | 43348b2 | failure | **NEEDS_REQUEST_FIX** |
| 49213285333 | wp/ci01b-shadow | CI01B-S4b | aaaa… | failure | **NEEDS_REQUEST_FIX** |
| 49213066604 | wp/ci01b-s5-timeout | CI01B-S5 | 30037e4 | **cancelled** | **STALE** |
| 49214103218 | wp/ci01b-s3-invalid-manifest | CI01B-S0 | ef0efa9 | success | **PASSED**（合法对照） |
| 4c | — | CI01B-S4c | — | **gh 422，无 run** | 无 |

macOS 消耗 **6 次**（额度 5–7）。

### A.3 样本 5 的关键实测结论

core job `04:33:07Z → 04:53:24Z`（**20 分 17 秒**，撞上 `timeout-minutes: 20`）：

- **job 结论 = `cancelled`**（不是 `timed_out`）
- **run 结论 = `cancelled`**
- collector → **STALE**（`cancelled → STALE` 分支）
- 日志原文行：`##[error]The operation was canceled.`

**所以：`timed_out → TIMEOUT` 分支仍然只有单元测试覆盖，没有真实 run 证据。**
要触发 `run conclusion = timed_out` 需要 workflow 级超时或 GitHub 侧特殊终止，
不是 job 的 `timeout-minutes`。

### A.4 派发时必须让 `--ref` 分支 tip 等于 `target_sha`

否则 run 的 `headSha` 是**分支 tip**，不是被测 SHA，会带来两个副作用：

1. 本地 collector 按 headSha 归因（`collect_results.py` 的 `sha = run_json.get("headSha") or args.sha`），
   证据目录会按 tip 命名，`stale` 字段被算成 `true`（假警报）；
2. 同一分支连续派发多个 `target_sha` 时会写进同一目录、互相覆盖。

**本手册的做法**：每个样本一个专属分支，分支 tip 就是 `target_sha`。
