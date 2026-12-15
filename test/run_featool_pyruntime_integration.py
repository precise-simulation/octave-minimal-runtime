#!/usr/bin/env python3
"""Run the Milestone 9 FEATool companion matrix through the exact APE."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile


def native_target() -> str:
    machine = platform.machine().lower()
    if machine not in {"amd64", "x86_64"}:
        raise SystemExit(f"Milestone 9 host must be x86-64, got {machine!r}")
    if sys.platform == "win32":
        return "win-x64"
    if sys.platform.startswith("linux"):
        return "linux-x64"
    if sys.platform == "darwin":
        return "macos-x64"
    raise SystemExit(f"unsupported Milestone 9 host platform: {sys.platform!r}")


def require_runtime_target(root: Path, target: str, label: str) -> None:
    manifest_path = root / "featool-pyruntime-companion.json"
    build_path = root / "PYRUNTIME-BUILD.json"
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        build = json.loads(build_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise SystemExit(f"{label} runtime provenance is unreadable: {exc}") from exc
    if manifest.get("platform") != target or build.get("platform") != target:
        raise SystemExit(
            f"{label} runtime target mismatch: expected {target}, "
            f"manifest={manifest.get('platform')!r}, build={build.get('platform')!r}"
        )


def stage_featool_root(
    source_root: Path,
    runtime_root: Path,
    target: str,
    destination: Path,
) -> Path:
    source_home = source_root / "featool"
    app_source = source_home / "app"
    python_source = source_home / "python"
    if not (app_source / "app_config.m").is_file() or not (python_source / "pyengine.m").is_file():
        raise SystemExit(
            f"FEATool source root does not contain the required app/python sources: {source_root}"
        )

    home = destination / "featool"
    shutil.copytree(app_source, home / "app", copy_function=shutil.copy2, symlinks=True)
    shutil.copytree(python_source, home / "python", copy_function=shutil.copy2, symlinks=True)
    runtime_destination = home / "_assets" / "bin" / "pyrt" / target
    runtime_destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(
        runtime_root,
        runtime_destination,
        copy_function=shutil.copy2,
        symlinks=True,
    )
    return destination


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
            "--no-init-path",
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
    parser.add_argument("--featool-source-root", required=True, type=Path)
    parser.add_argument("--production-root", required=True, type=Path)
    parser.add_argument("--fixture-root", required=True, type=Path)
    parser.add_argument("--target", required=True, choices=("win-x64", "linux-x64", "macos-x64"))
    args = parser.parse_args()

    ape = args.ape.resolve(strict=True)
    support = args.support_dir.resolve(strict=True)
    featool_source = args.featool_source_root.resolve(strict=True)
    production = args.production_root.resolve(strict=True)
    fixture = args.fixture_root.resolve(strict=True)
    harness = Path(__file__).resolve().parent
    host_target = native_target()
    if host_target != args.target:
        raise SystemExit(
            f"Milestone 9 target {args.target} does not match native host {host_target}"
        )
    require_runtime_target(production, args.target, "production")
    require_runtime_target(fixture, args.target, "fixture")

    with tempfile.TemporaryDirectory(prefix="featool-ms9-integration-") as temporary:
        stage_root = Path(temporary)
        production_stage = stage_featool_root(
            featool_source, production, args.target, stage_root / "production"
        )
        fixture_stage = stage_featool_root(
            featool_source, fixture, args.target, stage_root / "fixture"
        )

        run_case(
            ape=ape,
            support=support,
            featool_root=production_stage,
            harness=harness,
            target=args.target,
            mode="production",
            fixture_mode=None,
            sentinels=("FEATOOL_PYRUNTIME_R2=pass", "FEATOOL_PYRUNTIME_F1=pass"),
        )
        run_case(
            ape=ape,
            support=support,
            featool_root=fixture_stage,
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
            featool_root=fixture_stage,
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
            "missing-field",
            "wrong-type",
            "invalid-callback-arity",
            "zero-length",
            "oversized",
            "invalid-utf8",
            "invalid-json",
            "partial-header",
            "partial-frame",
            "order-violation",
        )
        for fixture_mode in terminal_modes:
            run_case(
                ape=ape,
                support=support,
                featool_root=fixture_stage,
                harness=harness,
                target=args.target,
                mode="terminal",
                fixture_mode=fixture_mode,
                sentinels=(f"FEATOOL_PYRUNTIME_F2=pass mode={fixture_mode}",),
            )

        run_case(
            ape=ape,
            support=support,
            featool_root=fixture_stage,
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
                featool_root=fixture_stage,
                harness=harness,
                target=args.target,
                mode="delay",
                fixture_mode="delay",
                sentinels=("FEATOOL_PYRUNTIME_F3=pass",),
            )
        run_case(
            ape=ape,
            support=support,
            featool_root=fixture_stage,
            harness=harness,
            target=args.target,
            mode="init_fail",
            fixture_mode="init-fail",
            sentinels=("FEATOOL_PYRUNTIME_F5=pass case=init-failure",),
        )
        run_case(
            ape=ape,
            support=support,
            featool_root=production_stage,
            harness=harness,
            target=args.target,
            mode="idle_death",
            fixture_mode=None,
            sentinels=("FEATOOL_PYRUNTIME_F5=pass case=idle-death",),
        )

    print(f"FEATOOL_PYRUNTIME_HOST_GATES={args.target}:pass")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
