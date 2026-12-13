#!/usr/bin/env python3
"""本地回归：ci-agent.yml 的 collect job 判定（假 PASS 缺陷）。

直接抽取 workflow 里 collect job「Write result.json」那一步的内联 Python 原文执行，
不重写判定逻辑；用环境变量 NEEDS / INPUTS 注入各种 job 组合。

用法：
  python3 scripts/ci/tests/run_collect_tests.py
  python3 scripts/ci/tests/run_collect_tests.py --verbose
"""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile

import yaml

REPO_ROOT = pathlib.Path(__file__).resolve().parents[3]
WORKFLOW = REPO_ROOT / ".github" / "workflows" / "ci-agent.yml"
JOB = "collect"

INPUTS = {
    "task_id": "WP-10A",
    "target_sha": "a" * 40,
    "manifest_path": "ci/requests/WP-10A.json",
    "attempt": "1",
}


def extract_inline_python() -> str:
    """从 collect job 的步骤里取出 heredoc 中的 Python 原文。"""
    data = yaml.safe_load(WORKFLOW.read_text(encoding="utf-8"))
    for step in data["jobs"][JOB]["steps"]:
        script = step.get("run") or ""
        match = re.search(r"python3 - <<'PY'\n(.*?)\nPY\s*$", script, re.DOTALL)
        if match:
            return match.group(1)
    raise RuntimeError("collect job 中找不到内联 Python")


# 用这个哨兵表示 "该 job 在 needs 里没有结论"（GitHub 下 job 未运行时 result 为 null）
NO_RESULT = object()


def run_collect(python_src: str, results: dict) -> dict:
    needs = {}
    for job, result in results.items():
        needs[job] = {"result": None if result is NO_RESULT else result, "outputs": {}}
    env = os.environ.copy()
    env.update({
        "NEEDS": json.dumps(needs),
        "INPUTS": json.dumps(INPUTS),
        "RUN_URL": "https://example.invalid/run/1",
        "RUN_ATTEMPT": "1",
    })
    with tempfile.TemporaryDirectory(prefix="ci-collect-test-") as tmp:
        proc = subprocess.run(
            [sys.executable, "-c", python_src],
            cwd=tmp,
            env=env,
            capture_output=True,
            text=True,
        )
        if proc.returncode != 0:
            raise RuntimeError(f"内联 Python 失败：\n{proc.stdout}\n{proc.stderr}")
        result = json.loads((pathlib.Path(tmp) / "ci-result" / "result.json").read_text(encoding="utf-8"))
    return result


# (validate, core, build, blocked-target, 期望状态, 说明)
CASES = [
    ("success", "success", "success", "skipped", "PASSED", "两个 job 都跑通"),
    ("success", "success", "skipped", "skipped", "PASSED", "只请求 core（合法）"),
    ("success", "skipped", "success", "skipped", "PASSED", "只请求 build（合法）"),
    ("success", "success", "cancelled", "skipped", "STALE", "build 被取消"),
    ("success", "success", NO_RESULT, "skipped", "STALE", "build 未运行"),
    ("success", "cancelled", "success", "skipped", "STALE", "core 被取消"),
    ("success", "cancelled", "cancelled", "skipped", "STALE", "两个都被取消"),
    ("success", NO_RESULT, NO_RESULT, "skipped", "STALE", "两个都未运行"),
    ("success", "skipped", "skipped", "skipped", "INFRA_ERROR", "什么都没跑"),
    ("success", "failure", "skipped", "skipped", "FAILED", "core 失败"),
    ("success", "skipped", "failure", "skipped", "FAILED", "build 失败"),
    ("success", "success", "failure", "skipped", "FAILED", "build 失败"),
    ("success", "failure", "failure", "skipped", "FAILED", "两个都失败"),
    ("success", "failure", "cancelled", "skipped", "STALE", "取消优先于失败"),
    ("success", "success", "success", "failure", "BLOCKED_TEST_TARGET_MISSING", "测试目标缺失"),
    ("success", "skipped", "skipped", "failure", "BLOCKED_TEST_TARGET_MISSING", "测试目标缺失优先"),
    ("failure", "skipped", "skipped", "skipped", "NEEDS_REQUEST_FIX", "validate 失败"),
    ("failure", "success", "success", "skipped", "NEEDS_REQUEST_FIX", "validate 失败优先"),
    ("cancelled", "success", "success", "skipped", "NEEDS_REQUEST_FIX", "validate 被取消"),
    ("skipped", "success", "success", "skipped", "NEEDS_REQUEST_FIX", "validate 未运行"),
]

# 旧判定（修复前）的等价实现，用于对照
LEGACY = """
import json, os, pathlib
needs = json.loads(os.environ["NEEDS"])
inputs = json.loads(os.environ["INPUTS"])
validate = needs.get("validate", {})
core = needs.get("core", {})
build = needs.get("build", {})
blocked = needs.get("blocked-target", {})
if validate.get("result") != "success":
    status = "NEEDS_REQUEST_FIX"
elif blocked.get("result") == "failure":
    status = "BLOCKED_TEST_TARGET_MISSING"
elif "failure" in (core.get("result"), build.get("result")):
    status = "FAILED"
else:
    status = "PASSED"
print(status)
"""


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--verbose", action="store_true")
    args = parser.parse_args()

    python_src = extract_inline_python()
    rows = []
    changed = 0
    for validate_r, core_r, build_r, blocked_r, expected, note in CASES:
        results = {
            "validate": validate_r,
            "core": core_r,
            "build": build_r,
            "blocked-target": blocked_r,
        }
        actual = run_collect(python_src, results)["status"]

        env = os.environ.copy()
        env.update({
            "NEEDS": json.dumps({
                k: {"result": None if v is NO_RESULT else v} for k, v in results.items()
            }),
            "INPUTS": json.dumps(INPUTS),
        })
        legacy = subprocess.run(
            [sys.executable, "-c", LEGACY], env=env, capture_output=True, text=True
        ).stdout.strip()

        if legacy != actual:
            changed += 1
        ok = actual == expected
        rows.append({
            "validate": validate_r, "core": core_r, "build": build_r,
            "blocked": blocked_r, "expected": expected, "actual": actual,
            "legacy": legacy, "pass": ok, "note": note,
        })
        mark = "PASS" if ok else "MISMATCH"
        flag = "  <-- 行为改变" if legacy != actual else ""
        def label(value: object) -> str:
            return "None" if value is NO_RESULT else str(value)

        print(f"[{mark}] validate={label(validate_r):<10} core={label(core_r):<10} "
              f"build={label(build_r):<10} blocked={label(blocked_r):<9} "
              f"-> {actual:<26} (旧: {legacy}){flag}")
        if args.verbose and not ok:
            print(f"         期望 {expected}：{note}")

    failed = [r for r in rows if not r["pass"]]
    print()
    print(f"合计 {len(rows)} 组：通过 {len(rows) - len(failed)}，不符合预期 {len(failed)}；"
          f"相对旧判定行为改变 {changed} 组")

    # 穷举对照：core/build 各取 5 种结论，共 25 组，与协调人的 25 组穷举对账。
    print()
    print("=== 25 组穷举（core × build，validate=success，blocked=skipped）===")
    values = ["success", "failure", "cancelled", "skipped", NO_RESULT]
    matrix_changed = 0
    matrix_passed = []
    for core_r in values:
        for build_r in values:
            results = {
                "validate": "success",
                "core": core_r,
                "build": build_r,
                "blocked-target": "skipped",
            }
            actual = run_collect(python_src, results)["status"]
            env = os.environ.copy()
            env.update({
                "NEEDS": json.dumps({
                    k: {"result": None if v is NO_RESULT else v} for k, v in results.items()
                }),
                "INPUTS": json.dumps(INPUTS),
            })
            legacy = subprocess.run(
                [sys.executable, "-c", LEGACY], env=env, capture_output=True, text=True
            ).stdout.strip()
            if legacy != actual:
                matrix_changed += 1
            if actual == "PASSED":
                matrix_passed.append((core_r, build_r))
    print(f"25 组中行为改变 {matrix_changed} 组；修正后仍判 PASSED 的组合 {len(matrix_passed)} 种："
          f"{[(('None' if c is NO_RESULT else c), ('None' if b is NO_RESULT else b)) for c, b in matrix_passed]}")
    return 0 if not failed else 1


if __name__ == "__main__":
    sys.exit(main())
