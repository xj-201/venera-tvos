#!/usr/bin/env python3
"""核对可信门禁基线内部自洽：校验器常量 vs JSON schema。

只读、只用标准库、不联网、不读被测 SHA。由 ci-agent.yml 的 validate job 在
执行校验器之前调用：两者都来自 origin/main，本脚本只负责发现"同一 ref 上
校验器与 schema 语义漂移"这种确定性缺陷。

退出码：0 = 自洽，1 = 漂移（应视为门禁故障，不得放行）。
"""

from __future__ import annotations

import json
import pathlib
import re
import sys

PROFILE_BLOCK_RE = re.compile(r"^PROFILES\s*=\s*\((.*?)\)", re.MULTILINE | re.DOTALL)
ALLOWED_BLOCK_RE = re.compile(r"^ALLOWED_KEYS\s*=\s*\{(.*?)\}", re.MULTILINE | re.DOTALL)
MIN_TIMEOUT_RE = re.compile(r"^MIN_TIMEOUT\s*=\s*(\d+)", re.MULTILINE)
MAX_TIMEOUT_RE = re.compile(r"^MAX_TIMEOUT\s*=\s*(\d+)", re.MULTILINE)


def _string_literals(block: str) -> tuple[str, ...]:
    return tuple(re.findall(r"""["']([^"']*)["']""", block))


def check(gate_dir: pathlib.Path) -> list[str]:
    problems: list[str] = []
    schema = json.loads((gate_dir / "request.schema.json").read_text(encoding="utf-8"))
    src = (gate_dir / "validate_request.py").read_text(encoding="utf-8")

    match = PROFILE_BLOCK_RE.search(src)
    if not match:
        problems.append("校验器缺少 PROFILES 常量")
    else:
        profiles = _string_literals(match.group(1))
        schema_profiles = tuple(schema["properties"]["profiles"]["items"]["enum"])
        if profiles != schema_profiles:
            problems.append(
                f"profiles 枚举不一致：校验器 {list(profiles)} / schema {list(schema_profiles)}"
            )

    match = ALLOWED_BLOCK_RE.search(src)
    if not match:
        problems.append("校验器缺少 ALLOWED_KEYS 常量")
    else:
        allowed = set(_string_literals(match.group(1)))
        schema_keys = set(schema["properties"])
        if allowed != schema_keys:
            problems.append(
                "字段集合不一致："
                f"仅校验器 {sorted(allowed - schema_keys)} / 仅 schema {sorted(schema_keys - allowed)}"
            )

    match = MIN_TIMEOUT_RE.search(src)
    if not match:
        problems.append("校验器缺少 MIN_TIMEOUT 常量")
    match_max = MAX_TIMEOUT_RE.search(src)
    if not match_max:
        problems.append("校验器缺少 MAX_TIMEOUT 常量")
    if match and match_max:
        tmin = schema["properties"]["timeout_minutes"]["minimum"]
        tmax = schema["properties"]["timeout_minutes"]["maximum"]
        if int(match.group(1)) != tmin or int(match_max.group(1)) != tmax:
            problems.append(
                f"超时区间不一致：校验器 {match.group(1)}..{match_max.group(1)} / schema {tmin}..{tmax}"
            )

    return problems


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if len(args) != 1:
        print("用法：check_gate_consistency.py <可信门禁目录>", file=sys.stderr)
        return 1
    gate_dir = pathlib.Path(args[0])
    try:
        problems = check(gate_dir)
    except (OSError, json.JSONDecodeError, KeyError) as exc:
        print(f"::error::无法核对门禁基线：{exc}")
        return 1
    if problems:
        for problem in problems:
            print(f"::error::{problem}")
        return 1
    print("可信校验器与 schema 自洽。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
