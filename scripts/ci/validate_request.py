#!/usr/bin/env python3
"""校验分支内 CI 请求 manifest（ci/requests/<WP-ID>.json）。

只用标准库，不引入生产依赖。输出 JSON 判定到 stdout（或 --json-out），
退出码：0 = OK，2 = NEEDS_REQUEST_FIX，3 = 读取/环境故障。

安全边界：manifest 只描述 profile 与聚焦过滤器，任何 command/url/env/secrets
字段一律拒绝；acceptance 只供人审，不拼入 shell。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys

PROFILES = ("core", "simulator", "build", "ui_smoke", "release")
ALLOWED_KEYS = {
    "schema_version",
    "task_id",
    "base_ref",
    "profiles",
    "focused_filters",
    "offline",
    "acceptance",
    "timeout_minutes",
    "report_to",
}
FORBIDDEN_KEYS = {
    "command",
    "commands",
    "script",
    "scripts",
    "shell",
    "run",
    "url",
    "urls",
    "download_url",
    "env",
    "environment",
    "secrets",
    "secret",
    "token",
    "credentials",
    "runner",
    "self_hosted",
}
TASK_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,39}$")
BASE_REF_RE = re.compile(r"^(main|integration/[A-Za-z0-9._-]+)$")
FILTER_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]{0,127}$")
SHA_RE = re.compile(r"^[0-9a-f]{40}$")
TEAM_TASK_RE = re.compile(r"^(task-)?[A-Za-z0-9._-]{1,60}$")
CONTROL_RE = re.compile(r"[\x00-\x1f\x7f]")

MAX_TIMEOUT = 60
MIN_TIMEOUT = 5


def _err(errors: list[str], msg: str) -> None:
    errors.append(msg)


def _check_text(errors: list[str], field: str, value, max_len: int) -> None:
    if not isinstance(value, str):
        _err(errors, f"{field} 必须是字符串")
        return
    if CONTROL_RE.search(value):
        _err(errors, f"{field} 含控制字符（换行/制表等）")
    if len(value) > max_len:
        _err(errors, f"{field} 超过 {max_len} 字符")


def validate(obj) -> list[str]:
    errors: list[str] = []
    if not isinstance(obj, dict):
        return ["manifest 顶层必须是 JSON 对象"]

    for key in obj:
        if key in FORBIDDEN_KEYS:
            _err(errors, f"拒绝字段 {key!r}：manifest 不允许命令、URL、环境变量或凭据")
        elif key not in ALLOWED_KEYS:
            _err(errors, f"未知字段 {key!r}：只允许 {sorted(ALLOWED_KEYS)}")

    if obj.get("schema_version") != 1:
        _err(errors, "schema_version 必须为整数 1")

    task_id = obj.get("task_id")
    if not isinstance(task_id, str) or not TASK_RE.match(task_id):
        _err(errors, "task_id 必须匹配 ^[A-Za-z0-9][A-Za-z0-9._-]{0,39}$")

    base_ref = obj.get("base_ref")
    if not isinstance(base_ref, str) or not BASE_REF_RE.match(base_ref):
        _err(errors, "base_ref 必须是 main 或 integration/<name>")

    profiles = obj.get("profiles")
    if not isinstance(profiles, list) or not profiles:
        _err(errors, "profiles 必须是非空数组")
        profiles = []
    else:
        if len(profiles) > len(PROFILES):
            _err(errors, "profiles 条目过多")
        seen = set()
        for p in profiles:
            if not isinstance(p, str) or p not in PROFILES:
                _err(errors, f"profiles 含非法值 {p!r}，只允许 {list(PROFILES)}")
                continue
            if p in seen:
                _err(errors, f"profiles 重复：{p}")
            seen.add(p)
        if "release" in seen and not {"core", "build"} <= seen:
            _err(errors, "release 必须同时包含 core 与 build")

    filters = obj.get("focused_filters", [])
    if not isinstance(filters, list):
        _err(errors, "focused_filters 必须是数组")
    else:
        if len(filters) > 50:
            _err(errors, "focused_filters 超过 50 条")
        seen_f = set()
        for f in filters:
            if not isinstance(f, str) or not FILTER_RE.match(f):
                _err(errors, f"focused_filters 非法类名 {f!r}")
                continue
            if f in seen_f:
                _err(errors, f"focused_filters 重复：{f}")
            seen_f.add(f)

    if obj.get("offline") is not True:
        _err(errors, "offline 必须为 true：测试不得访问真实第三方站点")

    acceptance = obj.get("acceptance", [])
    if not isinstance(acceptance, list):
        _err(errors, "acceptance 必须是数组")
    else:
        if len(acceptance) > 30:
            _err(errors, "acceptance 超过 30 条")
        for i, item in enumerate(acceptance):
            _check_text(errors, f"acceptance[{i}]", item, 300)

    timeout = obj.get("timeout_minutes")
    if not isinstance(timeout, int) or isinstance(timeout, bool):
        _err(errors, "timeout_minutes 必须是整数")
    elif not MIN_TIMEOUT <= timeout <= MAX_TIMEOUT:
        _err(errors, f"timeout_minutes 必须在 {MIN_TIMEOUT}..{MAX_TIMEOUT} 之间")

    report_to = obj.get("report_to")
    if report_to is not None:
        if not isinstance(report_to, dict):
            _err(errors, "report_to 必须是对象")
        else:
            for key in report_to:
                if key not in ("team_task", "pr"):
                    _err(errors, f"report_to 未知字段 {key!r}")
            if "team_task" in report_to:
                v = report_to["team_task"]
                if not isinstance(v, str) or not TEAM_TASK_RE.match(v):
                    _err(errors, "report_to.team_task 格式非法")
            if "pr" in report_to:
                v = report_to["pr"]
                if not isinstance(v, int) or isinstance(v, bool) or v < 1:
                    _err(errors, "report_to.pr 必须是正整数")

    return errors


def manifest_hash(obj) -> str:
    canonical = json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=True)
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def git_contains_sha(sha: str) -> tuple[bool, str]:
    """确认 SHA 存在于本仓库，并列出包含它的远程分支。"""
    try:
        exists = subprocess.run(
            ["git", "cat-file", "-e", f"{sha}^{{commit}}"],
            capture_output=True,
            text=True,
        )
    except OSError as exc:  # git 不存在
        return False, f"无法执行 git：{exc}"
    if exists.returncode != 0:
        return False, "提交不在本地仓库中（需先 fetch 目标 SHA）"

    contains = subprocess.run(
        ["git", "branch", "-r", "--contains", sha],
        capture_output=True,
        text=True,
    )
    branches = [
        line.strip().removeprefix("origin/")
        for line in contains.stdout.splitlines()
        if line.strip() and "->" not in line
    ]
    if not branches:
        return False, "SHA 不在任何远程分支上（可能是未推送的本地提交）"
    return True, ",".join(branches)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="校验 CI 请求 manifest")
    parser.add_argument("--manifest", required=True, help="manifest 路径")
    parser.add_argument("--sha", help="被测 40 位提交 SHA（信封中的 target_sha）")
    parser.add_argument("--require-sha", action="store_true", help="缺少 --sha 时判为无效")
    parser.add_argument("--check-git", action="store_true", help="确认 SHA 存在于本地仓库远程分支")
    parser.add_argument("--json-out", help="把判定 JSON 写入该文件")
    parser.add_argument("--github-output", help="把关键字段写入 GITHUB_OUTPUT")
    args = parser.parse_args(argv)

    verdict: dict = {
        "status": "OK",
        "task_id": None,
        "request_key": None,
        "manifest_hash": None,
        "profiles": [],
        "focused_filters": [],
        "timeout_minutes": None,
        "short_sha": None,
        "errors": [],
    }

    try:
        with open(args.manifest, "r", encoding="utf-8") as fh:
            raw = json.load(fh)
    except FileNotFoundError:
        verdict["status"] = "NEEDS_REQUEST_FIX"
        verdict["errors"].append(f"manifest 不存在：{args.manifest}")
        raw = None
    except json.JSONDecodeError as exc:
        verdict["status"] = "NEEDS_REQUEST_FIX"
        verdict["errors"].append(f"manifest 不是合法 JSON：{exc}")
        raw = None
    except OSError as exc:
        print(json.dumps({"status": "INFRA_ERROR", "errors": [f"读取 manifest 失败：{exc}"]}))
        return 3

    if raw is not None:
        verdict["errors"].extend(validate(raw))
        if isinstance(raw, dict):
            verdict["task_id"] = raw.get("task_id")
            verdict["profiles"] = raw.get("profiles") or []
            verdict["focused_filters"] = raw.get("focused_filters") or []
            verdict["timeout_minutes"] = raw.get("timeout_minutes")
            verdict["manifest_hash"] = manifest_hash(raw)

    if args.require_sha and not args.sha:
        verdict["errors"].append("信封缺少 target_sha")
    if args.sha:
        if not SHA_RE.match(args.sha):
            verdict["errors"].append("target_sha 必须是 40 位小写十六进制")
        else:
            verdict["short_sha"] = args.sha[:7]
            if args.check_git:
                ok, detail = git_contains_sha(args.sha)
                if not ok:
                    verdict["errors"].append(f"target_sha 校验失败：{detail}")
                else:
                    verdict["sha_branches"] = detail

    if verdict["errors"]:
        verdict["status"] = "NEEDS_REQUEST_FIX"

    if verdict["task_id"] and args.sha and verdict["manifest_hash"]:
        verdict["request_key"] = (
            f"{verdict['task_id']}:{args.sha}:{verdict['manifest_hash'][:16]}"
        )

    text = json.dumps(verdict, ensure_ascii=False, indent=2)
    print(text)
    if args.json_out:
        with open(args.json_out, "w", encoding="utf-8") as fh:
            fh.write(text + "\n")

    if args.github_output:
        lines = []
        for key in ("status", "request_key", "task_id", "timeout_minutes", "short_sha", "manifest_hash"):
            value = verdict.get(key)
            if value is None:
                value = ""
            lines.append(f"{key}={value}")
        lines.append("profiles=" + ",".join(verdict["profiles"]))
        lines.append("focused_filters=" + ",".join(verdict["focused_filters"]))
        with open(args.github_output, "a", encoding="utf-8") as fh:
            fh.write("\n".join(lines) + "\n")

    return 0 if verdict["status"] == "OK" else 2


if __name__ == "__main__":
    sys.exit(main())
