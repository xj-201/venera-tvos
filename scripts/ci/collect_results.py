#!/usr/bin/env python3
"""收集一次 GitHub Actions 运行的结果，生成 result.json 与中文 report.md。

只用标准库 + `gh`。只读 GitHub，不修改源码分支，不写回被测提交。
退出码：0 = 已收集（无论 PASS/FAIL），3 = 收集本身失败（INFRA_ERROR）。
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import re
import subprocess
import sys
import time

INFRA_MARKERS = (
    "could not resolve host",
    "tls handshake timeout",
    "connection reset by peer",
    "rate limit",
    "api rate limit exceeded",
    "the runner has received a shutdown signal",
    "lost communication with the server",
    "no space left on device",
    "failed to download",
    "unable to download",
    "error: brew",
    "brew install",
    "xcodegen: command not found",
    "failed to install",
    "provisioning profile",
    "no such file or directory: /applications/xcode",
    "the request was canceled due to the configured httpclient",
)

PHASE_BY_JOB = {
    "validate request": "prepare",
    "swift test (veneracore)": "core",
    "build unsigned tvos ipa": "build",
    "blocked target check": "simulator",
    "collect": "collect",
}

TEST_FAIL_RE = re.compile(r"Test Case '-\[([A-Za-z0-9_.]+) ([A-Za-z0-9_]+)\]' failed")
ERROR_RE = re.compile(r"(?:^|\s)error: (.+)$")
ASSERT_RE = re.compile(r"(XCTAssert\w*|XCTFail)\b.*failed")
# 真实 Swift 诊断格式：<path>.swift:<line>:<col>: error: <message>
# 旧正则写成 r"error: .*\.swift:\d+:\d+: error:"，要求 error: 出现在路径之前，
# 与真实格式顺序相反，导致 compile_error 恒为 False（缺陷 B-2）。
COMPILE_RE = re.compile(r"\.swift:\d+:\d+: error: ")


def run(cmd: list[str], cwd: str | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)


def run_retry(cmd: list[str], cwd: str | None = None, attempts: int = 3) -> subprocess.CompletedProcess:
    """GitHub API 偶发 TLS 超时，做有限重试；不做无限刷。"""
    proc = run(cmd, cwd)
    for delay in (5, 15):
        if proc.returncode == 0 or attempts <= 1:
            break
        low = (proc.stderr or "").lower()
        if not any(m in low for m in ("timeout", "connection", "temporarily", "502", "503", "504")):
            break
        attempts -= 1
        time.sleep(delay)
        proc = run(cmd, cwd)
    return proc


def gh_api(path: str, cwd: str) -> dict:
    proc = run_retry(["gh", "api", path], cwd=cwd)
    if proc.returncode != 0:
        raise RuntimeError(f"gh api {path} 失败：{proc.stderr.strip()[:500]}")
    return json.loads(proc.stdout)


def fetch_artifacts(run_id: str, cwd: str) -> list[dict]:
    try:
        raw = gh_api(f"repos/{{owner}}/{{repo}}/actions/runs/{run_id}/artifacts", cwd)
    except (RuntimeError, json.JSONDecodeError):
        return []
    return [
        {
            "name": a.get("name", ""),
            "size_in_bytes": a.get("size_in_bytes"),
            "expired": a.get("expired"),
            "url": a.get("archive_download_url", ""),
        }
        for a in raw.get("artifacts", [])
    ]


def fetch_run(run_id: str, cwd: str) -> tuple[dict, list[dict]]:
    """用 REST API 取 run 与 jobs；gh run view 不提供 run_attempt 字段。"""
    raw = gh_api(f"repos/{{owner}}/{{repo}}/actions/runs/{run_id}", cwd)
    jobs_raw = gh_api(
        f"repos/{{owner}}/{{repo}}/actions/runs/{run_id}/jobs?per_page=100", cwd
    )
    jobs = [
        {
            "name": job.get("name", ""),
            "status": job.get("status", ""),
            "conclusion": job.get("conclusion") or "",
            "url": job.get("html_url", ""),
            "steps": [
                {"name": s.get("name", ""), "conclusion": s.get("conclusion") or ""}
                for s in (job.get("steps") or [])
            ],
        }
        for job in jobs_raw.get("jobs", [])
    ]
    run_json = {
        "status": raw.get("status"),
        "conclusion": raw.get("conclusion"),
        "headSha": raw.get("head_sha"),
        "headBranch": raw.get("head_branch"),
        "event": raw.get("event"),
        "url": raw.get("html_url"),
        "attempt": raw.get("run_attempt"),
        "workflowName": raw.get("name"),
        "createdAt": raw.get("created_at"),
        "updatedAt": raw.get("updated_at"),
        "jobs": jobs,
    }
    return run_json, jobs


def job_phase(name: str) -> str:
    key = name.strip().lower()
    if key in PHASE_BY_JOB:
        return PHASE_BY_JOB[key]
    for prefix, phase in PHASE_BY_JOB.items():
        if key.startswith(prefix):
            return phase
    return "unknown"


def classify(run_json: dict, log_text: str) -> tuple[str, str, list[str]]:
    """返回 (status, phase, notes)。"""
    status = run_json.get("status")
    conclusion = (run_json.get("conclusion") or "").lower()
    notes: list[str] = []

    if status != "completed":
        return "RUNNING", "unknown", ["运行尚未结束，稍后重新收集"]

    jobs = run_json.get("jobs") or []
    failed_jobs = [j for j in jobs if (j.get("conclusion") or "").lower() in ("failure", "timed_out", "cancelled")]
    phase = job_phase(failed_jobs[0]["name"]) if failed_jobs else "unknown"

    if conclusion == "success":
        return "PASSED", "all", notes
    if conclusion == "cancelled":
        return "STALE", phase, ["运行被取消：可能已有新 SHA 取代该请求"]
    if conclusion == "timed_out":
        return "TIMEOUT", phase, ["运行超时，按基础设施/耗时异常处理"]
    if conclusion in ("action_required", "startup_failure", "stale"):
        return "INFRA_ERROR", phase, [f"运行未能正常开始：{conclusion}"]

    low = log_text.lower()
    infra_hits = [m for m in INFRA_MARKERS if m in low]
    if infra_hits:
        return "INFRA_ERROR", phase, [f"命中基础设施异常标记：{m}" for m in infra_hits[:5]]

    if any(job_phase(j["name"]) == "prepare" for j in failed_jobs):
        return "NEEDS_REQUEST_FIX", "prepare", ["请求校验失败，不是代码失败"]

    # blocked-target 失败不等于代码失败：它是「测试目标缺失」，与 ci-agent.yml
    # 内联 collect 的 BLOCKED_TEST_TARGET_MISSING 保持同一语义。若不单列，
    # 这个状态会被下面通用的 FAILED 吞掉（B-5）。
    # 优先级：真实代码失败（core/build）必须盖过「目标缺失」，否则一个编译
    # 失败会被误报成「测试目标没配好」，把排查引到错误方向。
    code_failed = [
        j for j in failed_jobs if job_phase(j["name"]) in ("core", "build")
    ]
    if not code_failed and any(
        job_phase(j["name"]) == "simulator" for j in failed_jobs
    ):
        return (
            "BLOCKED_TEST_TARGET_MISSING",
            "simulator",
            ["测试目标缺失，不是代码失败；该项不得记为 PASS"],
        )

    if failed_jobs:
        notes.append("失败 job：" + "、".join(j["name"] for j in failed_jobs))
    return "FAILED", phase, notes


def extract(log_text: str) -> dict:
    failed_tests = []
    seen_tests = set()
    for module_cls, method in TEST_FAIL_RE.findall(log_text):
        label = f"{module_cls}.{method}"
        if label not in seen_tests:
            seen_tests.add(label)
            failed_tests.append(label)

    errors = []
    seen_err = set()
    for line in log_text.splitlines():
        m = ERROR_RE.search(line.strip())
        if not m:
            continue
        msg = m.group(1).strip()
        if len(msg) < 4 or msg in seen_err:
            continue
        seen_err.add(msg)
        errors.append(msg[:400])
        if len(errors) >= 25:
            break

    assertions = []
    for line in log_text.splitlines():
        if ASSERT_RE.search(line) and len(assertions) < 15:
            assertions.append(line.strip()[:400])

    return {
        "failed_tests": failed_tests,
        "errors": errors,
        "assertions": assertions,
        "compile_error": bool(COMPILE_RE.search(log_text)),
    }


def md_escape(text: str) -> str:
    return text.replace("|", "\\|")


def write_report(path: str, result: dict) -> None:
    status = result["status"]
    lines = [
        f"# {result['task_id']} CI 报告（{result['short_sha']} / attempt {result['attempt']}）",
        "",
        f"- 状态：**{status}**",
        f"- 结论：{result['verdict']}",
        f"- 精确 SHA：`{result['sha']}`",
        f"- 运行：{result['run_url']}（GitHub run attempt {result['run_attempt']}）",
        f"- request key：`{result.get('request_key') or 'N/A'}`",
        f"- 生成时间：{result['generated_at']}",
        "",
        "## 逐 job 状态",
        "",
        "| Job | 阶段 | 结论 |",
        "|---|---|---|",
    ]
    for job in result["jobs"]:
        lines.append(
            f"| {md_escape(job['name'])} | {job['phase']} | {job['conclusion'] or job['status']} |"
        )

    if result["failed_tests"]:
        lines += ["", "## 失败测试", ""]
        lines += [f"- `{t}`" for t in result["failed_tests"]]

    if result["errors"]:
        lines += ["", "## 关键错误", ""]
        lines += [f"- `{md_escape(e)}`" for e in result["errors"]]

    if result["assertions"]:
        lines += ["", "## 断言失败", ""]
        lines += [f"- `{md_escape(a)}`" for a in result["assertions"]]

    lines += ["", "## 必要 / 可选检查", ""]
    for check in result["checks"]:
        lines.append(
            f"- [{check['kind']}] {check['name']}：{check['conclusion']}"
            + (f"（{check['note']}）" if check.get("note") else "")
        )

    if result.get("artifacts"):
        lines += ["", "## 产物", ""]
        for art in result["artifacts"]:
            size = art.get("size_in_bytes") or 0
            lines.append(f"- {art['name']}（{size / 1048576:.1f} MiB）：{art['url']}")

    if result["skipped"]:
        lines += ["", "## 未执行（NOT_RUN / SKIP）", ""]
        lines += [f"- {s['name']}：{s['reason']}" for s in result["skipped"]]

    lines += ["", "## 下一步", "", result["next_step"], ""]

    with open(path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines))


def verdict_text(status: str) -> tuple[str, str]:
    if status == "PASSED":
        return (
            "允许进入人工集成审查（不代表自动合并，也不代表真机验收通过）",
            "把精确 SHA、run 链接和本报告交集成负责人做人工复审。",
        )
    if status == "FAILED":
        return ("代码或测试失败", "回原分支修复并推送新 SHA，重新提交 CI_REQUEST。")
    if status == "NEEDS_REQUEST_FIX":
        return ("请求无效，不是代码失败", "按报告中的字段错误修正 manifest 后重新提交。")
    if status == "INFRA_ERROR":
        return ("基础设施异常，不计为代码失败", "查看平台证据；确认恢复后最多重试一次并保留首轮记录。")
    if status == "TIMEOUT":
        return ("运行超时", "检查是否有悬挂的异步测试；修复后推送新 SHA。")
    if status == "STALE":
        return ("结果已过期", "以最新 SHA 的运行结果为准，旧 PASS 不解锁新 HEAD。")
    return ("运行中", "等待运行结束后重新收集。")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="收集 GitHub Actions 运行结果")
    parser.add_argument("--run-id", required=True)
    parser.add_argument("--task-id", required=True)
    parser.add_argument("--sha", help="期望的 SHA；与实际不一致时标记 stale")
    parser.add_argument("--attempt", type=int, default=1)
    parser.add_argument("--out-dir")
    parser.add_argument("--manifest", help="可选：manifest 路径，用于记录 request key")
    parser.add_argument("--repo", default=".")
    parser.add_argument("--with-artifacts", action="store_true")
    parser.add_argument("--print-reply", action="store_true")
    args = parser.parse_args(argv)

    repo = args.repo
    try:
        run_json, jobs_raw = fetch_run(args.run_id, repo)
    except (RuntimeError, json.JSONDecodeError) as exc:
        print(json.dumps({"status": "INFRA_ERROR", "errors": [str(exc)]}, ensure_ascii=False))
        return 3

    sha = run_json.get("headSha") or args.sha or ""
    short = sha[:7] if sha else "unknown"
    # 协议里的 attempt 是重试序号（由请求方给出）；GitHub 的 run_attempt 是同一 run 的重跑次数，
    # 两者语义不同，不能混用，否则同一 SHA 的两次请求会写进同一目录。
    gh_attempt = run_json.get("attempt") or 1
    out_dir = args.out_dir or os.path.join(
        "agent-reports", "ci", args.task_id, short, f"attempt-{args.attempt}"
    )
    logs_dir = os.path.join(out_dir, "logs")
    os.makedirs(logs_dir, exist_ok=True)

    log_text = ""
    log_proc = run_retry(["gh", "run", "view", args.run_id, "--log-failed"], repo)
    if log_proc.returncode == 0 and log_proc.stdout.strip():
        log_text = log_proc.stdout
        with open(os.path.join(logs_dir, "failed.log"), "w", encoding="utf-8") as fh:
            fh.write(log_text)
    else:
        full = run_retry(["gh", "run", "view", args.run_id, "--log"], repo)
        if full.returncode == 0:
            log_text = full.stdout
            with open(os.path.join(logs_dir, "run.log"), "w", encoding="utf-8") as fh:
                fh.write(log_text)

    if args.with_artifacts:
        run_retry(["gh", "run", "download", args.run_id, "-D", os.path.join(logs_dir, "artifacts")], repo)

    artifacts = fetch_artifacts(args.run_id, repo)
    status, phase, notes = classify(run_json, log_text)
    extracted = extract(log_text)

    jobs = []
    for job in jobs_raw:
        jobs.append(
            {
                "name": job["name"],
                "phase": job_phase(job["name"]),
                "status": job["status"],
                "conclusion": job["conclusion"],
                "url": job["url"],
                "steps": job["steps"],
            }
        )

    profiles = []
    request_key = None
    if args.manifest and os.path.exists(args.manifest):
        try:
            with open(args.manifest, "r", encoding="utf-8") as fh:
                manifest_obj = json.load(fh)
            profiles = manifest_obj.get("profiles") or []
            canonical = json.dumps(
                manifest_obj, sort_keys=True, separators=(",", ":"), ensure_ascii=True
            )
            digest = hashlib.sha256(canonical.encode("utf-8")).hexdigest()[:16]
            request_key = f"{args.task_id}:{sha}:{digest}"
        except (OSError, json.JSONDecodeError):
            profiles = []

    def job_state(match: dict | None) -> str:
        if not match:
            return "NOT_RUN"
        return match["conclusion"] or match["status"].upper()

    checks = []
    for profile in profiles or ["core", "build"]:
        if profile == "core":
            match = next((j for j in jobs if j["phase"] == "core"), None)
            checks.append(
                {
                    "kind": "必要",
                    "name": "swift test (core)",
                    "conclusion": job_state(match),
                    "note": "" if match else "本次运行未包含该 job",
                }
            )
        elif profile == "build":
            match = next((j for j in jobs if j["phase"] == "build"), None)
            checks.append(
                {
                    "kind": "必要",
                    "name": "tvOS unsigned Release build",
                    "conclusion": job_state(match),
                    "note": "" if match else "本次运行未包含该 job",
                }
            )
        elif profile in ("simulator", "ui_smoke", "release"):
            checks.append(
                {
                    "kind": "可选",
                    "name": profile,
                    "conclusion": "NOT_RUN",
                    "note": "测试目标未就绪，按 CI_RUNNER 规则不伪装成 PASS",
                }
            )

    skipped = []
    for profile in ("simulator", "ui_smoke"):
        if profile in (profiles or []):
            skipped.append({"name": profile, "reason": "BLOCKED_TEST_TARGET_MISSING（WP-13 未提供测试目标）"})
        else:
            skipped.append({"name": profile, "reason": "本请求未包含该 profile（NOT_RUN）"})
    if "release" not in (profiles or []):
        skipped.append({"name": "release", "reason": "本请求未包含 release 档位（NOT_RUN）"})
    skipped.append({"name": "真机验收", "reason": "按 WP-14 由人工执行，CI 不覆盖"})

    verdict, next_step = verdict_text(status)
    result = {
        "schema_version": 1,
        "task_id": args.task_id,
        "sha": sha,
        "short_sha": short,
        "status": status,
        "conclusion": run_json.get("conclusion"),
        "phase": phase,
        "verdict": verdict,
        "next_step": next_step,
        "notes": notes,
        "request_key": request_key,
        "run_id": str(args.run_id),
        "attempt": args.attempt,
        "run_attempt": gh_attempt,
        "run_url": run_json.get("url"),
        "workflow": run_json.get("workflowName"),
        "branch": run_json.get("headBranch"),
        "event": run_json.get("event"),
        "created_at": run_json.get("createdAt"),
        "updated_at": run_json.get("updatedAt"),
        "stale": bool(args.sha and sha and args.sha != sha),
        "jobs": jobs,
        "checks": checks,
        "skipped": skipped,
        "failed_tests": extracted["failed_tests"],
        "errors": extracted["errors"],
        "assertions": extracted["assertions"],
        "compile_error": extracted["compile_error"],
        "artifacts": artifacts,
        "logs": logs_dir,
        "generated_at": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }

    with open(os.path.join(out_dir, "result.json"), "w", encoding="utf-8") as fh:
        json.dump(result, fh, ensure_ascii=False, indent=2)
        fh.write("\n")
    write_report(os.path.join(out_dir, "report.md"), result)

    print(
        json.dumps(
            {
                "status": status,
                "sha": sha,
                "run_url": result["run_url"],
                "out_dir": out_dir,
                "failed_tests": result["failed_tests"][:5],
            },
            ensure_ascii=False,
        )
    )
    if args.print_reply:
        print(
            f"[{args.task_id}] {status} @ {short} — {verdict}\n"
            f"run: {result['run_url']}\nreport: {os.path.join(out_dir, 'report.md')}"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
