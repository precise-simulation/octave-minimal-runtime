#!/usr/bin/env python3
"""Run the Milestone 9 FEATool companion matrix through the exact APE."""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import subprocess
import sys


def octave_path(path: Path, target: str) -> str:
    value = str(path.resolve()).replace("\\", "/")
    if target == "win-x64" and len(value) >= 3 and value[1:3] == ":/":
        value = f"/{value[0].upper()}/{value[3:]}"
    if "'" in value:
        raise SystemExit(f"Octave qualification path contains an unsupported quote: {value}")
    return value


def expression(
    support: Path,
    featool_root: Path,
    harness: Path,
    target: str,
    mode: str,
) -> str:
    parts = [
        support,
        featool_root / "featool" / "app",
        featool_root / "featool" / "python",
        harness,
    ]
    prefix = " ".join(f"addpath('{octave_path(path, target)}');" for path in parts)
    return f"{prefix} featool_pyruntime_companion_integration('{mode}');"


def run_case(
    *,
    ape: Path,
    support: Path,
    featool_root: Path,
    harness: Path,
    target: str,
    mode: str,
    fixture_mode: str | None,
    sentinels: tuple[str, ...],
) -> None:
    env = os.environ.copy()
    if fixture_mode is None:
        env.pop("FEATOOL_MS9_FIXTURE_MODE", None)
    else:
        env["FEATOOL_MS9_FIXTURE_MODE"] = fixture_mode

    completed = subprocess.run(
        [
            str(ape),
            "--no-init-file",
            "--no-site-file",
            "--quiet",
            "--eval",
            expression(support, featool_root, harness, target, mode),
        ],
        env=env,
        check=False,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=120,
    )
    combined = completed.stdout + completed.stderr
    missing = [sentinel for sentinel in sentinels if sentinel not in combined]
    if completed.returncode != 0 or missing:
        print(f"case={mode} fixture={fixture_mode or 'production'}", file=sys.stderr)
        print(combined, file=sys.stderr)
        if completed.returncode != 0:
            print(f"APE exit code: {completed.returncode}", file=sys.stderr)
        if missing:
            print(f"missing sentinels: {missing}", file=sys.stderr)
        raise SystemExit(1)

    for sentinel in sentinels:
        line = next(line for line in combined.splitlines() if sentinel in line)
        print(line)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--ape", required=True, type=Path)
    parser.add_argument("--support-dir", required=True, type=Path)
    parser.add_argument("--production-root", required=True, type=Path)
    parser.add_argument("--fixture-root", required=True, type=Path)
    parser.add_argument("--target", required=True, choices=("win-x64", "linux-x64", "macos-x64"))
    args = parser.parse_args()

    ape = args.ape.resolve(strict=True)
    support = args.support_dir.resolve(strict=True)
    production = args.production_root.resolve(strict=True)
    fixture = args.fixture_root.resolve(strict=True)
    harness = Path(__file__).resolve().parent

    run_case(
        ape=ape,
        support=support,
        featool_root=production,
        harness=harness,
        target=args.target,
        mode="production",
        fixture_mode=None,
        sentinels=("FEATOOL_PYRUNTIME_R2=pass", "FEATOOL_PYRUNTIME_F1=pass"),
    )
    run_case(
        ape=ape,
        support=support,
        featool_root=fixture,
        harness=harness,
        target=args.target,
        mode="backend",
        fixture_mode="backend",
        sentinels=(
            "FEATOOL_PYRUNTIME_R3=pass",
            "FEATOOL_PYRUNTIME_R4=pass",
            "FEATOOL_PYRUNTIME_F4=pass",
        ),
    )
    run_case(
        ape=ape,
        support=support,
        featool_root=fixture,
        harness=harness,
        target=args.target,
        mode="codec",
        fixture_mode="codec",
        sentinels=("FEATOOL_PYRUNTIME_R5=pass",),
    )

    terminal_modes = (
        "child-exit",
        "wrong-version",
        "wrong-id",
        "extra-field",
        "zero-length",
        "oversized",
        "invalid-utf8",
        "invalid-json",
        "partial-frame",
        "order-violation",
    )
    for fixture_mode in terminal_modes:
        run_case(
            ape=ape,
            support=support,
            featool_root=fixture,
            harness=harness,
            target=args.target,
            mode="terminal",
            fixture_mode=fixture_mode,
            sentinels=(f"FEATOOL_PYRUNTIME_F2=pass mode={fixture_mode}",),
        )

    run_case(
        ape=ape,
        support=support,
        featool_root=fixture,
        harness=harness,
        target=args.target,
        mode="write_failure",
        fixture_mode="write-failure",
        sentinels=("FEATOOL_PYRUNTIME_F2=pass mode=write-failure",),
    )
    if args.target == "win-x64":
        run_case(
            ape=ape,
            support=support,
            featool_root=fixture,
            harness=harness,
            target=args.target,
            mode="delay",
            fixture_mode="delay",
            sentinels=("FEATOOL_PYRUNTIME_F3=pass",),
        )
    run_case(
        ape=ape,
        support=support,
        featool_root=fixture,
        harness=harness,
        target=args.target,
        mode="init_fail",
        fixture_mode="init-fail",
        sentinels=("FEATOOL_PYRUNTIME_F5=pass case=init-failure",),
    )
    run_case(
        ape=ape,
        support=support,
        featool_root=production,
        harness=harness,
        target=args.target,
        mode="idle_death",
        fixture_mode=None,
        sentinels=("FEATOOL_PYRUNTIME_F5=pass case=idle-death",),
    )

    print(f"FEATOOL_PYRUNTIME_MILESTONE9={args.target}:pass")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
