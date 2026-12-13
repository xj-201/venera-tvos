# CI-01-B 五类失败样本 —— 可执行派发手册

> 状态：**材料已就绪，真实 run 全部 NOT_RUN**。
> 阻塞原因见 `agent-reports/CI-01-B.md` §1：`ci/ci-01-shadow` 不在 `ci-agent.yml` 第 65 行的分支白名单内。
> 本手册里的命令**只要把分支换成白名单内的分支**就能原样执行。别人照做即可跑。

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
| 1 编译失败 | FAILED | `classify()` 第 171–173 行：failed_jobs 非空、非 prepare 阶段 | NOT_RUN |
| 2 单测失败 | FAILED | 同上；`extract()` 第 179–183 行提取用例名 | NOT_RUN |
| 3 无效 manifest | NEEDS_REQUEST_FIX | `classify()` 第 168–169 行：失败 job 属 prepare 阶段 | NOT_RUN（本地已证） |
| 4 派发失败 | 派发被拒 / NEEDS_REQUEST_FIX | 4c 无 run；4a/4b → 第 168–169 行 | NOT_RUN（本地已证） |
| 5 超时 | TIMEOUT | `classify()` 第 158–159 行 | NOT_RUN（且可达性存疑） |
| D-C7 取消 | STALE | `classify()` 第 156–157 行 | NOT_RUN（本地已证） |
