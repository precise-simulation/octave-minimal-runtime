#!/usr/bin/env python3
"""Run the Milestone 9 production-Tk gate through the exact Cosmopolitan APE."""

from __future__ import annotations

import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

from run_featool_pyruntime_integration import (
    native_target,
    octave_path,
    require_runtime_target,
    stage_featool_root,
)


def expression(support: Path, featool_root: Path, harness: Path, target: str) -> str:
    parts = [
        support,
        featool_root / "featool" / "app",
        featool_root / "featool" / "python",
        harness,
    ]
    prefix = " ".join(f"addpath('{octave_path(path, target)}');" for path in parts)
    return f"{prefix} featool_pyruntime_real_tk_integration();"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--ape", required=True, type=Path)
    parser.add_argument("--support-dir", required=True, type=Path)
    parser.add_argument("--featool-source-root", required=True, type=Path)
    parser.add_argument("--production-root", required=True, type=Path)
    parser.add_argument("--target", required=True, choices=("win-x64", "linux-x64", "macos-x64"))
    args = parser.parse_args()

    ape = args.ape.resolve(strict=True)
    support = args.support_dir.resolve(strict=True)
    featool_source = args.featool_source_root.resolve(strict=True)
    production = args.production_root.resolve(strict=True)
    harness = Path(__file__).resolve().parent
    host_target = native_target()
    if host_target != args.target:
        raise SystemExit(
            f"Milestone 9 target {args.target} does not match native host {host_target}"
        )
    require_runtime_target(production, args.target, "production")

    with tempfile.TemporaryDirectory(prefix="featool-ms9-real-tk-") as temporary:
        staged = stage_featool_root(
            featool_source, production, args.target, Path(temporary) / "production"
        )
        completed = subprocess.run(
            [
                str(ape),
                "--no-init-file",
                "--no-site-file",
                "--no-init-path",
                "--quiet",
                "--eval",
                expression(support, staged, harness, args.target),
            ],
            check=False,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=120,
        )

    combined = completed.stdout + completed.stderr
    sentinel = "FEATOOL_PYRUNTIME_REAL_TK=pass"
    if completed.returncode != 0 or sentinel not in combined:
        print(combined, file=sys.stderr)
        if completed.returncode != 0:
            print(f"APE exit code: {completed.returncode}", file=sys.stderr)
        if sentinel not in combined:
            print(f"missing sentinel: {sentinel}", file=sys.stderr)
        return 1

    line = next(line for line in combined.splitlines() if sentinel in line)
    print(line)
    print(f"FEATOOL_PYRUNTIME_REAL_TK_GATES={args.target}:pass")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
