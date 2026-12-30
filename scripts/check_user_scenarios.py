"""Run Monsee acceptance checks and write a machine-readable report under .scratch."""

from __future__ import annotations

import argparse
import json
import os
import platform
import signal
import statistics
import subprocess
import sys
import tempfile
import time
from collections import Counter
from pathlib import Path
from xml.etree import ElementTree

from scripts.user_scenarios import SCENARIOS, Scenario

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "app" / "build"
APP = BUILD / "Monsee.app"
PRODUCT_TIMEOUT = 240
CONTEXT_TIMEOUT = 100
PUBLIC_WEB_CASES = {
    "wikipedia_next_results": ("02", 1),
    "bbc_headlines": ("bbc-open-headlines", 1),
    "wikimedia_photo_facts": ("26", 3),
}
PROTOCOL_TESTS = {
    "test_everyday_request_first_try[switch-to-safari]": "tests/bench/everyday_requests/test_everyday_requests.py",
    "test_real_wire_planner_receives_private_hint_or_falls_back": "tests/test_monsee_hybrid.py",
}


def execute(args: list[str], timeout: int, *, env: dict[str, str] | None = None) -> str:
    """Terminate the diagnostic and its child processes on timeout or interruption."""
    with subprocess.Popen(
        args, cwd=ROOT, env=env, start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
    ) as process:
        try:
            rc = process.wait(timeout=timeout)
        except (subprocess.TimeoutExpired, KeyboardInterrupt) as exc:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            if isinstance(exc, KeyboardInterrupt):
                raise
            return "timeout"
    return f"exit_{rc}"


def protocol_checks(scenarios: list[Scenario], out: Path) -> dict:
    selected = sorted({key for item in scenarios for key in item.evidence})
    nodes = [f"{PROTOCOL_TESTS[key]}::{key}" for key in selected]
    report = out / "protocol.xml"
    result = execute([sys.executable, "-m", "pytest", "-q", f"--junitxml={report}", *nodes], 90)
    grouped: dict[str, list[bool | None]] = {name: [] for name in selected}
    if report.is_file() and result in {"exit_0", "exit_1"}:
        for check in ElementTree.parse(report).iter("testcase"):
            name = check.attrib.get("name", "")
            for key in selected:
                if name == key or name.startswith(key + "["):
                    failed = any(check.find(tag) is not None for tag in ("error", "failure"))
                    grouped[key].append(None if check.find("skipped") is not None else not failed)
    checks = {}
    for key, cases in grouped.items():
        if False in cases:
            checks[key] = False
        else:
            expected_count = 4 if key == "test_real_wire_planner_receives_private_hint_or_falls_back" else 1
            if len(cases) == expected_count and all(cases):
                checks[key] = True
    return {"checks": checks, "process": result}


def mac_preflight() -> str | None:
    if platform.system() != "Darwin":
        return "macOS required"
    if not (APP / "Contents/MacOS/Monsee").is_file():
        return "Run make app-debug first"
    for name in ("Monsee", "FixtureApp"):
        if subprocess.run(["pgrep", "-x", name], stdout=subprocess.DEVNULL).returncode == 0:
            return f"Already running: {name}"
    return None


def mac_check(group: str, out: Path) -> dict:
    report = out / f"{group}.json"
    fixture = None
    try:
        flag, timeout = "--check-product", PRODUCT_TIMEOUT
        if group == "context":
            fixture_path = BUILD / "FixtureApp.app/Contents/MacOS/FixtureApp"
            if not fixture_path.is_file():
                return {"blocked": "FixtureApp is missing"}
            fixture = subprocess.Popen(
                [str(fixture_path), "--screen-context-fixture"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
            )
            flag, timeout = "--check-screen-context", CONTEXT_TIMEOUT
        result = execute([str(APP / "Contents/MacOS/Monsee"), flag, str(report)], timeout)
        if not report.is_file() or result == "timeout":
            return {"blocked": f"Diagnostic did not produce a report ({result})"}
        raw = json.loads(report.read_text())
        if group == "product":
            checks = raw["checks"]
            if not (checks.get("screen_capture_permission") and checks.get("accessibility_permission")):
                return {
                    "blocked": "Missing Screen Recording or Accessibility permission",
                    "checks": checks,
                    "process": result,
                }
            timings = raw.get("timings_ms", {})
        else:
            if raw.get("failure") in {"permissions", "fixture"}:
                return {"blocked": raw["failure"], "process": result}
            checks = {"ocr_ax": raw.get("ocr_ax", False), "described": raw.get("described", False)}
            timings = {key: raw[key] for key in ("ocr_ms", "vlm_ms") if key in raw}
        return {"checks": checks, "timings_ms": timings, "process": result}
    except (OSError, ValueError, KeyError) as exc:
        return {"blocked": type(exc).__name__}
    finally:
        if fixture is not None and fixture.poll() is None:
            fixture.terminate()
            try:
                fixture.wait(timeout=5)
            except subprocess.TimeoutExpired:
                fixture.kill()
                fixture.wait()


def public_web_check(scenarios: list[Scenario], out: Path) -> dict:
    selected = {key: PUBLIC_WEB_CASES[key] for item in scenarios for key in item.evidence}
    report = out / "public-web.json"
    env = {**os.environ, "MONSEE_PUBLIC_WEB_CASES": ",".join(sorted({case for case, _ in selected.values()})),
           "MONSEE_PUBLIC_WEB_MIC": "0", "MONSEE_PUBLIC_WEB_PCM": "0"}
    process = execute([str(APP / "Contents/MacOS/Monsee"), "--check-public-web", str(report)], 180, env=env)
    if not report.is_file() or process == "timeout":
        return {"blocked": f"Public sites diagnostic did not produce a report ({process})"}
    try:
        raw = json.loads(report.read_text())
        checks = {}
        timings = {}
        for key, (case, expected_rows) in selected.items():
            rows = [row for row in raw.get("scenarios", []) if row.get("id") == case]
            statuses = [row.get("status") for row in rows]
            if "failed" in statuses:
                checks[key] = False
            elif len(rows) == expected_rows:
                acceptable = {"passed"} if case == "02" else {"passed", "partial"}
                if all(status in acceptable for status in statuses):
                    checks[key] = True
                elif case == "02" and statuses == ["partial"]:
                    checks[key] = False
            if len(rows) == 1 and isinstance(rows[0].get("elapsed_ms"), int):
                timings[f"{key}_ms"] = rows[0]["elapsed_ms"]
        return {"checks": checks, "timings_ms": timings, "process": process, "blocked": raw.get("blocked")}
    except (OSError, ValueError, AttributeError, TypeError) as exc:
        return {"blocked": type(exc).__name__}


def evaluate(item: Scenario, groups: dict[str, dict]) -> dict:
    row = {
        "id": item.id,
        "command": item.command,
        "variant": item.variant,
        "setup": item.setup,
        "expected": item.expected,
        "group": item.group,
        "remaining": item.remaining,
    }
    if not item.group:
        return {**row, "status": "pending"}
    group = groups[item.group]
    checks = {key: group.get("checks", {}).get(key) for key in item.evidence}
    if group.get("blocked"):
        status = "blocked"
    elif False in checks.values():
        status = "failed"
    elif None in checks.values():
        status = "blocked"
    else:
        status = "partial" if item.remaining else "passed"
    return {**row, "status": status, "checks": checks, "blocked": group.get("blocked")}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mac", action="store_true", help="Run signed GUI diagnostics in the active Mac session")
    parser.add_argument("--ids", nargs="+", choices=[item.id for item in SCENARIOS], help="Select acceptance cases")
    parser.add_argument("--runs", type=int, default=1, help="Repeat the selected checks")
    parser.add_argument("--strict", action="store_true", help="Require every selected scenario to pass in full")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")

    items = [item for item in SCENARIOS if not args.ids or item.id in args.ids]
    scratch = ROOT / ".scratch"
    scratch.mkdir(exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix="user-scenarios-", dir=scratch))
    print(out, flush=True)
    git = ["git", "-C", str(ROOT)]
    metadata = {
        "git_sha": subprocess.check_output([*git, "rev-parse", "HEAD"], text=True).strip(),
        "working_tree_dirty": bool(subprocess.check_output([*git, "status", "--porcelain"])),
        "platform": platform.platform(),
        "python": platform.python_version(),
        "expected_local_model": "qwen3-vl:4b-instruct",
    }
    if args.mac and platform.system() == "Darwin" and APP.is_dir():
        signature = subprocess.run(["codesign", "-dvv", str(APP)], capture_output=True, text=True)
        metadata["app_cdhash"] = next(
            (line.partition("=")[2] for line in signature.stderr.splitlines() if line.startswith("CDHash=")), None
        )

    runs = []
    timings: dict[str, list[float]] = {}
    totals: Counter = Counter()
    for index in range(1, args.runs + 1):
        results = {}
        run_dir = out / f"run-{index:03}"
        run_dir.mkdir()
        for group in dict.fromkeys(item.group for item in items if item.group):
            print(f"Run {index} · {group}", flush=True)
            start = time.monotonic()
            if group == "protocol":
                result = protocol_checks([item for item in items if item.group == group], run_dir)
            else:
                blocker = mac_preflight() if args.mac else "Enable --mac to run GUI diagnostics"
                if blocker:
                    result = {"blocked": blocker}
                elif group == "public_web":
                    result = public_web_check([item for item in items if item.group == group], run_dir)
                else:
                    result = mac_check(group, run_dir)
            result["duration_ms"] = round((time.monotonic() - start) * 1000)
            results[group] = result
            for key, value in result.get("timings_ms", {}).items():
                timings.setdefault(f"{group}.{key}", []).append(value)

        rows = [evaluate(item, results) for item in items]
        counts = Counter(row["status"] for row in rows)
        totals.update(counts)
        runs.append({"number": index, "results": rows, "groups": results, "counts": counts})
        summary = {
            key: {
                "samples": values,
                "median_ms": statistics.median(values),
                **({"p95_ms": sorted(values)[(95 * len(values) + 99) // 100 - 1]} if len(values) >= 30 else {}),
            }
            for key, values in timings.items()
        }
        report = {"environment": metadata, "runs": runs, "timings": summary, "counts": totals}
        (out / "report.json").write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")
        print(dict(counts), flush=True)
    return int(
        any(status != "passed" for status in totals) if args.strict else bool(totals["failed"] or totals["blocked"])
    )


if __name__ == "__main__":
    sys.exit(main())
