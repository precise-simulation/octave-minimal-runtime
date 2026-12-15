#!/usr/bin/env python3
"""Create a test-only runtime copy with the Milestone 9 fixture bootstrap."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import shutil


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--production-root", required=True, type=Path)
    parser.add_argument("--fixture-bootstrap", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()

    source = args.production_root.resolve(strict=True)
    bootstrap_source = args.fixture_bootstrap.resolve(strict=True)
    output = args.output.resolve(strict=False)
    if output.exists():
        raise SystemExit(f"fixture output already exists: {output}")

    manifest_path = source / "featool-pyruntime-companion.json"
    build_path = source / "PYRUNTIME-BUILD.json"
    if not manifest_path.is_file() or not build_path.is_file():
        raise SystemExit("production runtime is missing companion provenance")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if (
        manifest.get("format_version") != 1
        or manifest.get("protocol_version") != 1
        or manifest.get("backend") != "pyruntime.backend:run"
        or manifest.get("max_frame_bytes") != 67_108_864
        or manifest.get("launch") != {"argv": ["-I", "-S", "-B"], "inherit_cwd": True}
        or manifest.get("bootstrap", {}).get("file") != "featool_pyruntime_companion.py"
    ):
        raise SystemExit("production companion manifest is not the Milestone 9 contract")

    build = json.loads(build_path.read_text(encoding="utf-8"))
    if (
        build.get("format_version") != 2
        or build.get("packaging") != "nuitka-package"
        or build.get("platform") != manifest.get("platform")
        or build.get("mock") is not False
        or build.get("backend") != {"module": "pyruntime.backend", "entry": "run"}
        or build.get("qualification", {}).get("exact_bridge_runtime_probe") != "pass"
    ):
        raise SystemExit("production PyRuntime build is not the qualified real-package contract")

    shutil.copytree(source, output, copy_function=shutil.copy2, symlinks=True)
    bootstrap = output / "featool_pyruntime_companion.py"
    shutil.copy2(bootstrap_source, bootstrap)
    manifest["bootstrap"]["sha256"] = sha256_file(bootstrap)
    (output / "featool-pyruntime-companion.json").write_text(
        json.dumps(manifest, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
        newline="\n",
    )
    print(
        "FEATOOL_PYRUNTIME_FIXTURE=pass "
        f"platform={manifest['platform']} bootstrap_sha256={manifest['bootstrap']['sha256']}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
