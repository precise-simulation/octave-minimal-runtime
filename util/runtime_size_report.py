#!/usr/bin/env python3
"""Report the installed-size composition of a packaged Octave runtime tree."""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import re
from typing import Any


NATIVE_SUFFIXES = (".dll", ".dylib", ".mex", ".oct", ".so")
VERSION_SUFFIX_RE = re.compile(r"(?:[._-](?:v?\d+(?:[._-]\d+)*))+$", re.IGNORECASE)
MANIFEST_NAME = "runtime-manifest.json"


def regular_file_size(path: Path) -> int:
    return path.stat().st_size


def native_family(name: str) -> str | None:
    lower = name.lower()
    stem: str | None = None
    if ".so." in lower:
        stem = name[: lower.index(".so.")]
    else:
        for suffix in NATIVE_SUFFIXES:
            if lower.endswith(suffix):
                stem = name[: -len(suffix)]
                break
    if stem is None:
        return None
    if stem.lower().startswith("lib") and len(stem) > 3:
        stem = stem[3:]
    stem = VERSION_SUFFIX_RE.sub("", stem)
    return stem.lower() or None


def extension_group(name: str) -> str:
    lower = name.lower()
    if ".so." in lower or lower.endswith(".so"):
        return ".so"
    return Path(name).suffix.lower() or "[no extension]"


def directory_ancestors(relative: Path) -> list[str]:
    parents: list[str] = []
    current = relative.parent
    while current != Path("."):
        parents.append(current.as_posix())
        current = current.parent
    return parents


def sorted_totals(values: dict[str, int], limit: int) -> list[dict[str, Any]]:
    return [
        {"name": name, "bytes": size}
        for name, size in sorted(values.items(), key=lambda item: (-item[1], item[0]))[:limit]
    ]


def inventory(runtime_root: Path, top_files: int, top_directories: int, top_families: int) -> dict[str, Any]:
    if not runtime_root.is_dir():
        raise ValueError(f"runtime root is not a directory: {runtime_root}")

    regular_files = 0
    symlinks = 0
    directories = 0
    payload_bytes = 0
    largest_files: list[tuple[int, str]] = []
    directory_bytes: dict[str, int] = defaultdict(int)
    extension_bytes: dict[str, int] = defaultdict(int)
    extension_files: Counter[str] = Counter()
    family_bytes: dict[str, int] = defaultdict(int)
    family_files: Counter[str] = Counter()

    for path in sorted(runtime_root.rglob("*"), key=lambda item: item.as_posix()):
        relative = path.relative_to(runtime_root)
        if relative == Path(MANIFEST_NAME):
            continue
        if path.is_symlink():
            symlinks += 1
            continue
        if path.is_dir():
            directories += 1
            continue
        if not path.is_file():
            continue

        size = regular_file_size(path)
        regular_files += 1
        payload_bytes += size
        relative_text = relative.as_posix()
        largest_files.append((size, relative_text))

        for directory in directory_ancestors(relative):
            directory_bytes[directory] += size

        suffix = extension_group(path.name)
        extension_bytes[suffix] += size
        extension_files[suffix] += 1

        family = native_family(path.name)
        if family is not None:
            family_bytes[family] += size
            family_files[family] += 1

    largest_files.sort(key=lambda item: (-item[0], item[1]))
    families = sorted(family_bytes, key=lambda name: (-family_bytes[name], name))[:top_families]
    extensions = sorted(extension_bytes, key=lambda name: (-extension_bytes[name], name))

    return {
        "payload_bytes": payload_bytes,
        "regular_files": regular_files,
        "symlinks": symlinks,
        "directories": directories,
        "largest_files": [
            {"path": path, "bytes": size} for size, path in largest_files[:top_files]
        ],
        "largest_directories": sorted_totals(directory_bytes, top_directories),
        "native_library_families": [
            {"name": name, "bytes": family_bytes[name], "files": family_files[name]}
            for name in families
        ],
        "extensions": [
            {"name": name, "bytes": extension_bytes[name], "files": extension_files[name]}
            for name in extensions
        ],
    }


def manifest_summary(runtime_root: Path, runtime: dict[str, Any]) -> dict[str, Any] | None:
    path = runtime_root / MANIFEST_NAME
    if not path.is_file():
        return None
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"runtime manifest is not a JSON object: {path}")
    declared_bytes = data.get("payload_bytes")
    declared_files = data.get("payload_files")
    if not isinstance(declared_bytes, int) or not isinstance(declared_files, int):
        raise ValueError(f"runtime manifest lacks integer payload totals: {path}")
    if declared_bytes != runtime["payload_bytes"] or declared_files != runtime["regular_files"]:
        raise ValueError(
            "runtime inventory does not match runtime-manifest.json: "
            f"bytes {runtime['payload_bytes']} != {declared_bytes}, "
            f"files {runtime['regular_files']} != {declared_files}"
        )
    return {
        "payload_bytes": declared_bytes,
        "payload_files": declared_files,
        "matches_inventory": True,
    }


def archive_inventory(paths: list[Path], payload_bytes: int) -> list[dict[str, Any]]:
    result: list[dict[str, Any]] = []
    for path in paths:
        if not path.is_file():
            raise ValueError(f"archive is not a file: {path}")
        size = path.stat().st_size
        result.append(
            {
                "name": path.name,
                "bytes": size,
                "payload_ratio": (size / payload_bytes) if payload_bytes else None,
            }
        )
    return result


def load_baseline(path: Path | None) -> dict[str, Any] | None:
    if path is None:
        return None
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"baseline report is not a JSON object: {path}")
    return data


def comparison(report: dict[str, Any], baseline: dict[str, Any] | None) -> dict[str, Any] | None:
    if baseline is None:
        return None
    current_bytes = int(report["runtime"]["payload_bytes"])
    baseline_runtime = baseline.get("runtime", {})
    baseline_bytes = int(baseline_runtime.get("payload_bytes", 0))
    archive_baseline = {
        str(item.get("name")): int(item.get("bytes", 0))
        for item in baseline.get("archives", [])
        if isinstance(item, dict) and item.get("name")
    }
    archive_deltas = []
    for item in report.get("archives", []):
        previous = archive_baseline.get(item["name"])
        if previous is None:
            continue
        archive_deltas.append(
            {
                "name": item["name"],
                "bytes_delta": int(item["bytes"]) - previous,
                "baseline_bytes": previous,
            }
        )
    return {
        "payload_bytes_delta": current_bytes - baseline_bytes,
        "baseline_payload_bytes": baseline_bytes,
        "archive_deltas": archive_deltas,
    }


def mib(value: int) -> str:
    return f"{value / 1048576:.3f} MiB"


def render_text(report: dict[str, Any]) -> str:
    runtime = report["runtime"]
    lines = [
        f"label: {report['label']}",
        f"payload: {runtime['payload_bytes']} bytes ({mib(runtime['payload_bytes'])})",
        f"regular_files: {runtime['regular_files']}",
        f"symlinks: {runtime['symlinks']}",
        f"directories: {runtime['directories']}",
    ]
    if report.get("manifest") is not None:
        lines.append("runtime_manifest_totals: match")
    lines.extend(("", "archives:"))
    if report["archives"]:
        for item in report["archives"]:
            ratio = item["payload_ratio"]
            ratio_text = "n/a" if ratio is None else f"{ratio:.4f}"
            lines.append(f"  {item['name']}: {item['bytes']} bytes ({mib(item['bytes'])}), payload_ratio={ratio_text}")
    else:
        lines.append("  [none]")

    lines.extend(("", "largest files:"))
    for item in runtime["largest_files"]:
        lines.append(f"  {item['bytes']:>12}  {item['path']}")

    lines.extend(("", "largest directories (recursive):"))
    for item in runtime["largest_directories"]:
        lines.append(f"  {item['bytes']:>12}  {item['name']}")

    lines.extend(("", "native library families:"))
    for item in runtime["native_library_families"]:
        lines.append(f"  {item['bytes']:>12}  files={item['files']:>3}  {item['name']}")

    comparison_data = report.get("comparison")
    if comparison_data is not None:
        lines.extend(
            (
                "",
                "baseline comparison:",
                f"  payload_bytes_delta: {comparison_data['payload_bytes_delta']:+d}",
            )
        )
        for item in comparison_data["archive_deltas"]:
            lines.append(f"  {item['name']}: {item['bytes_delta']:+d} bytes")

    return "\n".join(lines) + "\n"


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime-root", type=Path, required=True)
    parser.add_argument("--label", required=True)
    parser.add_argument("--archive", type=Path, action="append", default=[])
    parser.add_argument("--baseline-report", type=Path)
    parser.add_argument("--output-json", type=Path, required=True)
    parser.add_argument("--output-text", type=Path, required=True)
    parser.add_argument("--top-files", type=int, default=30)
    parser.add_argument("--top-directories", type=int, default=30)
    parser.add_argument("--top-families", type=int, default=30)
    return parser


def main() -> int:
    args = build_parser().parse_args()
    runtime_root = args.runtime_root.resolve()
    runtime = inventory(runtime_root, args.top_files, args.top_directories, args.top_families)
    report: dict[str, Any] = {
        "format_version": 1,
        "label": args.label,
        "runtime": runtime,
        "manifest": manifest_summary(runtime_root, runtime),
        "archives": archive_inventory([path.resolve() for path in args.archive], runtime["payload_bytes"]),
    }
    report["comparison"] = comparison(report, load_baseline(args.baseline_report))

    args.output_json.parent.mkdir(parents=True, exist_ok=True)
    args.output_text.parent.mkdir(parents=True, exist_ok=True)
    args.output_json.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    args.output_text.write_text(render_text(report), encoding="utf-8")
    print(render_text(report), end="")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
