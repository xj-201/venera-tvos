#!/usr/bin/env python3
"""CI-01-B 本地可执行验证（无需 macOS、无需派发真实 run）。

覆盖四组本地可证明的证据：
  A. 分支白名单：复刻 ci-agent.yml 第 65 行正则，对真实远程分支求值
  B. 无效 manifest：真实调用 scripts/ci/validate_request.py，21 组畸形样本 + 合法对照
  C. 派发失败：真实调用 validate_request.py --check-git，4 组无效 SHA + 对照
  D. 状态判定：真实导入 collect_results.py 的 classify()/extract()，
     以及原样抽出的 ci-agent.yml collect job 内联 python

用法（在 worktree 根目录）：
    python3 ci/shadow-samples/local_checks.py

退出码：0 = 全部断言通过；1 = 有断言不符。
本脚本只读仓库、只写临时目录，不改任何被跟踪文件。
"""

from __future__ import annotations

import importlib.util
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github/workflows/ci-agent.yml"
SAMPLES = ROOT / "ci/shadow-samples"

failures: list[str] = []


def check(label: str, actual, expected) -> None:
    ok = actual == expected
    print(f"  [{'PASS' if ok else 'FAIL'}] {label}: {actual!r}"
          + ("" if ok else f"  (期望 {expected!r})"))
    if not ok:
        failures.append(label)


def load_module(name: str, rel: str):
    spec = importlib.util.spec_from_file_location(name, ROOT / rel)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def group_a_branch_whitelist() -> None:
    print("\n=== A. 分支白名单（ci-agent.yml 第 65 行正则）===")
    src = WORKFLOW.read_text(encoding="utf-8")
    m = re.search(r"grep -Eq '(\^\(origin/\(main\|integration/\|wp/\)\))'", src)
    if not m:
        m = re.search(r"grep -Eq '(\^\(origin/\([^']+\))'", src)
    pattern = m.group(1) if m else r"^(origin/(main|integration/|wp/))"
    print(f"  正则: {pattern}")
    rex = re.compile(pattern)

    remote = subprocess.run(["git", "ls-remote", "--heads", "origin"],
                            cwd=ROOT, capture_output=True, text=True).stdout
    branches = [l.split("refs/heads/")[1] for l in remote.splitlines() if "refs/heads/" in l]
    print(f"  origin 上的分支（{len(branches)} 个）:")
    for b in sorted(branches):
        ref = "origin/" + b
        print(f"    {ref:<45}{'允许' if rex.match(ref) else '拒绝'}")

    check("origin/main 允许", bool(rex.match("origin/main")), True)
    check("origin/wp/wp-09b-landing 允许", bool(rex.match("origin/wp/wp-09b-landing")), True)
    check("origin/ci/ci-01-shadow 被拒绝", bool(rex.match("origin/ci/ci-01-shadow")), False)


def group_b_invalid_manifest() -> None:
    print("\n=== B. 无效 manifest（真实执行 scripts/ci/validate_request.py）===")
    good = {"schema_version": 1, "task_id": "CI01B", "base_ref": "main",
            "profiles": ["core"], "offline": True, "timeout_minutes": 20}
    cases: list[tuple[str, dict | None, str | None]] = []

    def add(name, obj=None, raw=None):
        cases.append((name, obj, raw))

    c = dict(good); c["unknown_field"] = "x"; add("unknown_field", c)
    c = dict(good); c["command"] = "rm -rf /"; add("command", c)
    c = dict(good); c["url"] = "http://evil.example"; add("url", c)
    c = dict(good); c["env"] = {"A": "B"}; add("env", c)
    c = dict(good); c["secrets"] = "TOKEN"; add("secrets", c)
    c = dict(good); c["profiles"] = ["fuzz"]; add("bad_profile", c)
    c = dict(good); c["offline"] = False; add("offline_false", c)
    c = dict(good); c["timeout_minutes"] = 61; add("timeout_61", c)
    c = dict(good); c["timeout_minutes"] = 4; add("timeout_4", c)
    c = dict(good); c["timeout_minutes"] = 20.5; add("timeout_float", c)
    c = dict(good); c["focused_filters"] = ["Bad-Filter; rm -rf /"]; add("inject_filter", c)
    c = dict(good); c["profiles"] = ["release"]; add("release_without_core_build", c)
    c = dict(good); c["task_id"] = "bad task/../id"; add("bad_task_id", c)
    c = dict(good); c["base_ref"] = "feature/x"; add("bad_base_ref", c)
    c = dict(good); c["acceptance"] = ["第一行\n第二行"]; add("acceptance_newline", c)
    c = dict(good); c["profiles"] = ["core", "core"]; add("dup_profile", c)
    c = dict(good); c["schema_version"] = 2; add("schema_version_2", c)
    c = dict(good); del c["timeout_minutes"]; add("missing_timeout", c)
    c = dict(good); c["report_to"] = {"unknown": "x"}; add("report_to_unknown", c)
    add("not_json_object", raw="[1,2,3]")
    add("broken_json", raw='{"schema_version": 1, "task_id": ')
    add("empty_object", {})

    with tempfile.TemporaryDirectory() as td:
        tdp = pathlib.Path(td)
        results = []
        for name, obj, raw in cases:
            p = tdp / f"{name}.json"
            p.write_text(raw if raw is not None else json.dumps(obj, ensure_ascii=False),
                         encoding="utf-8")
            pr = subprocess.run(
                [sys.executable, "scripts/ci/validate_request.py", "--manifest", str(p),
                 "--sha", "0" * 40, "--require-sha"],
                cwd=ROOT, capture_output=True, text=True)
            v = json.loads(pr.stdout)
            results.append((name, pr.returncode, v))
            print(f"  {name:<28} rc={pr.returncode}  {v['status']:<20} "
                  f"{(v['errors'] or [''])[0][:70]}")

        check(f"{len(results)} 组畸形 manifest 全部 NEEDS_REQUEST_FIX",
              sum(1 for _, _, v in results if v["status"] == "NEEDS_REQUEST_FIX"), len(results))
        check(f"{len(results)} 组退出码全部为 2",
              sum(1 for _, rc, _ in results if rc == 2), len(results))

        ctrl = tdp / "control.json"
        ctrl.write_text(json.dumps(good), encoding="utf-8")
        pr = subprocess.run([sys.executable, "scripts/ci/validate_request.py",
                             "--manifest", str(ctrl), "--sha", "0" * 40, "--require-sha"],
                            cwd=ROOT, capture_output=True, text=True)
        check("合法对照判 OK", json.loads(pr.stdout)["status"], "OK")
        check("合法对照退出码 0", pr.returncode, 0)

    # 仓库内随附的样本 3 manifest 也必须被拒绝
    s3 = SAMPLES / "CI01B-S3-invalid-manifest.json"
    if s3.exists():
        pr = subprocess.run([sys.executable, "scripts/ci/validate_request.py",
                             "--manifest", str(s3), "--sha", "0" * 40, "--require-sha"],
                            cwd=ROOT, capture_output=True, text=True)
        v = json.loads(pr.stdout)
        check("随附样本 3 manifest 判 NEEDS_REQUEST_FIX", v["status"], "NEEDS_REQUEST_FIX")
        print(f"    错误原文: {v['errors'][0]}")


def group_c_dispatch_failure() -> None:
    print("\n=== C. 派发失败（真实执行 validate_request.py --check-git）===")
    good = {"schema_version": 1, "task_id": "CI01B", "base_ref": "main",
            "profiles": ["core"], "offline": True, "timeout_minutes": 20}
    with tempfile.TemporaryDirectory() as td:
        tdp = pathlib.Path(td)
        mf = tdp / "good.json"
        mf.write_text(json.dumps(good), encoding="utf-8")

        # 造一个未推送提交对象（不产生分支/不移动 HEAD）
        tree = subprocess.run(["git", "rev-parse", "HEAD^{tree}"], cwd=ROOT,
                              capture_output=True, text=True).stdout.strip()
        env = {**os.environ,
               "GIT_AUTHOR_NAME": "ci-01-b", "GIT_AUTHOR_EMAIL": "ci-01-b@example.com",
               "GIT_COMMITTER_NAME": "ci-01-b", "GIT_COMMITTER_EMAIL": "ci-01-b@example.com"}
        unpushed = subprocess.run(["git", "commit-tree", tree, "-p", "HEAD",
                                   "-m", "ci01b-unpushed-probe"],
                                  cwd=ROOT, capture_output=True, text=True, env=env).stdout.strip()

        cases = [
            ("不存在 SHA", "a" * 40, "NEEDS_REQUEST_FIX"),
            ("SHA 只有 39 位", "a" * 39, "NEEDS_REQUEST_FIX"),
            ("SHA 含大写", "A" * 40, "NEEDS_REQUEST_FIX"),
            ("未推送的本地提交", unpushed, "NEEDS_REQUEST_FIX"),
        ]
        for name, sha, expected in cases:
            pr = subprocess.run([sys.executable, "scripts/ci/validate_request.py",
                                 "--manifest", str(mf), "--sha", sha, "--require-sha",
                                 "--check-git"], cwd=ROOT, capture_output=True, text=True)
            v = json.loads(pr.stdout)
            print(f"  {name:<20} rc={pr.returncode}  {v['status']:<20} "
                  f"{(v['errors'] or [''])[0][:80]}")
            check(f"{name} → {expected}", v["status"], expected)

        main_sha = subprocess.run(["git", "rev-parse", "origin/main"], cwd=ROOT,
                                  capture_output=True, text=True).stdout.strip()
        pr = subprocess.run([sys.executable, "scripts/ci/validate_request.py",
                             "--manifest", str(mf), "--sha", main_sha, "--require-sha",
                             "--check-git"], cwd=ROOT, capture_output=True, text=True)
        v = json.loads(pr.stdout)
        print(f"  {'对照 origin/main':<20} rc={pr.returncode}  {v['status']:<20} "
              f"sha_branches={v.get('sha_branches')}")
        check("真实 origin/main SHA 判 OK", v["status"], "OK")


def group_d_classify() -> None:
    print("\n=== D1. collect_results.py classify()（真实导入执行）===")
    cr = load_module("cr", "scripts/ci/collect_results.py")

    def job(name, concl):
        return {"name": name, "status": "completed", "conclusion": concl}

    cases = [
        ("样本1 编译失败", dict(conclusion="failure",
                            jobs=[job("Validate request", "success"),
                                  job("Swift Test (VeneraCore)", "failure")]), "FAILED"),
        ("样本2 单测失败", dict(conclusion="failure",
                            jobs=[job("Validate request", "success"),
                                  job("Swift Test (VeneraCore)", "failure")]), "FAILED"),
        ("样本3 无效 manifest", dict(conclusion="failure",
                                jobs=[job("Validate request", "failure")]), "NEEDS_REQUEST_FIX"),
        ("样本5 run 级 timed_out", dict(conclusion="timed_out",
                                       jobs=[job("Swift Test (VeneraCore)", "timed_out")]), "TIMEOUT"),
        ("样本5/D-C7 job 级 cancelled", dict(conclusion="cancelled",
                                            jobs=[job("Swift Test (VeneraCore)", "cancelled")]), "STALE"),
        ("对照 全绿", dict(conclusion="success",
                        jobs=[job("Validate request", "success"),
                              job("Swift Test (VeneraCore)", "success")]), "PASSED"),
        ("对照 startup_failure", dict(conclusion="startup_failure", jobs=[]), "INFRA_ERROR"),
        ("对照 action_required", dict(conclusion="action_required", jobs=[]), "INFRA_ERROR"),
        ("对照 stale", dict(conclusion="stale", jobs=[]), "INFRA_ERROR"),
        ("对照 未完成", dict(status="in_progress", conclusion=None, jobs=[]), "RUNNING"),
    ]
    for name, kw, expected in cases:
        st, phase, notes = cr.classify({"status": kw.pop("status", "completed"),
                                        "jobs": kw.pop("jobs", []), **kw}, "")
        print(f"  {name:<28} {st:<20} phase={phase:<10} {' / '.join(notes)[:50]}")
        check(f"{name} → {expected}", st, expected)

    print("\n=== D2. collect_results.py extract()（真实导入执行）===")
    compile_log = ("/Users/runner/work/x/Tests/Foo.swift:12:9: error: "
                   "cannot convert value of type 'String' to specified type 'Int'\n")
    test_log = ("Test Case '-[VeneraCoreTests.CI01BFailingTests testAlwaysFails]' failed "
                "(0.002 seconds)\n")
    e1 = cr.extract(compile_log)
    e2 = cr.extract(test_log)
    print(f"  编译日志 errors={e1['errors']} compile_error={e1['compile_error']}")
    print(f"  单测日志 failed_tests={e2['failed_tests']} compile_error={e2['compile_error']}")
    check("单测失败能提取到用例名",
          e2["failed_tests"], ["VeneraCoreTests.CI01BFailingTests.testAlwaysFails"])
    check("编译错误能进 errors", bool(e1["errors"]), True)
    # CI-01-A 的 aaf3761 已修 COMPILE_RE（原先要求两段 "error:"，真实 Swift 行只
    # 有一处 "path:行:列: error:"）。这里断言的是**修复后**的正确行为：真实错误行必须命中。
    check("COMPILE_RE 能匹配真实 swift 错误行（aaf3761 修复后）",
          bool(cr.COMPILE_RE.search(compile_log.strip())), True)


def group_e_collect_job() -> None:
    print("\n=== E. ci-agent.yml collect job 内联 python（原样抽出执行）===")
    src = WORKFLOW.read_text(encoding="utf-8")
    m = re.search(r"python3 - <<'PY'\n(.*?)\n {10}PY\n", src, re.S)
    if not m:
        print("  [FAIL] 未能从 workflow 抽出内联 python")
        failures.append("collect inline python 抽取")
        return
    body = "\n".join(l[10:] if l.startswith(" " * 10) else l
                     for l in m.group(1).splitlines())

    inputs = {"task_id": "CI01B", "target_sha": "0" * 40,
              "manifest_path": "ci/requests/CI01B.json", "attempt": "1"}
    cases = [
        ("样本1 编译失败", {"validate": {"result": "success"}, "core": {"result": "failure"},
                       "build": {"result": "success"}}, "FAILED"),
        ("样本2 单测失败", {"validate": {"result": "success"}, "core": {"result": "failure"},
                       "build": {"result": "success"}}, "FAILED"),
        ("样本3 无效 manifest", {"validate": {"result": "failure"}, "core": {"result": "skipped"},
                            "build": {"result": "skipped"}}, "NEEDS_REQUEST_FIX"),
        # CI-01-A 的 2323fb7 已修假 PASS：cancelled 不再落进 else，写 STALE。
        ("样本5 core 被取消/超时", {"validate": {"result": "success"},
                              "core": {"result": "cancelled"},
                              "build": {"result": "skipped"}}, "STALE"),
        ("对照 core/build 全 skipped", {"validate": {"result": "success"},
                                       "core": {"result": "skipped"},
                                       "build": {"result": "skipped"}}, "INFRA_ERROR"),
        ("对照 全绿", {"validate": {"result": "success"}, "core": {"result": "success"},
                    "build": {"result": "success"}}, "PASSED"),
    ]
    with tempfile.TemporaryDirectory() as td:
        tdp = pathlib.Path(td)
        script = tdp / "collect_inline.py"
        script.write_text(body, encoding="utf-8")
        for name, needs, expected in cases:
            work = tdp / f"w_{abs(hash(name))}"
            work.mkdir()
            env = {**os.environ, "NEEDS": json.dumps(needs), "INPUTS": json.dumps(inputs),
                   "RUN_URL": "https://github.com/xj-201/venera-tvos/actions/runs/0",
                   "RUN_ATTEMPT": "1"}
            subprocess.run([sys.executable, str(script)], cwd=work, env=env,
                           capture_output=True, text=True)
            rj = work / "ci-result" / "result.json"
            status = json.loads(rj.read_text(encoding="utf-8"))["status"] if rj.exists() else "MISSING"
            print(f"  {name:<24} 写出 status = {status:<22} 期望 {expected}")
            check(f"collect job {name}", status, expected.split("（")[0])


def main() -> int:
    print(f"worktree: {ROOT}")
    print(f"HEAD: {subprocess.run(['git','rev-parse','--short','HEAD'],cwd=ROOT,capture_output=True,text=True).stdout.strip()}")
    group_a_branch_whitelist()
    group_b_invalid_manifest()
    group_c_dispatch_failure()
    group_d_classify()
    group_e_collect_job()
    print("\n" + "=" * 70)
    if failures:
        print(f"结果：{len(failures)} 项不符")
        for f in failures:
            print("  -", f)
        return 1
    print("结果：全部断言通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
