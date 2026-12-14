#!/usr/bin/env python3
"""Validate and stage the promoted Windows headless runtime."""

from __future__ import annotations

import argparse
import gzip
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
from typing import Any


SOURCE_VERSION = "11.3.0"
SOURCE_ARCHIVE = "featool-octave-runtime-win-x64-headless.tar.gz"
RUNNER_ARCHIVE = "featool-octave-runtime-win-x64-headless-runner.tar.zst"
MANIFEST_NAME = "runtime-manifest.json"
SOURCE_EVIDENCE_NAME = "source-build-evidence.json"
COMPARISON_EVIDENCE_NAME = "source-build-comparison.json"
REPRODUCIBILITY_EVIDENCE_NAME = "source-reproducibility-evidence.json"
QUALIFICATION_EVIDENCE_NAME = "source-minimal-qualification-evidence.json"
SELECTION_RECEIPT_NAME = "windows-headless-selection.json"


class PromotionError(RuntimeError):
    pass


def sha256(path: Path) -> str:
    state = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            state.update(chunk)
    return state.hexdigest()


def stream_sha256(stream: Any) -> str:
    state = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        state.update(chunk)
    return state.hexdigest()


def gzip_tar_sha256(archive: Path) -> str:
    try:
        with gzip.open(archive, "rb") as stream:
            return stream_sha256(stream)
    except OSError as exc:
        raise PromotionError(f"Could not decompress gzip archive {archive}: {exc}") from exc


def zstd_tar_sha256(archive: Path) -> str:
    zstd = shutil.which("zstd") or shutil.which("zstd.exe")
    if not zstd:
        raise PromotionError("zstd is required to validate the runner archive payload")
    process = subprocess.Popen(
        [zstd, "-q", "-d", "-c", str(archive)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    assert process.stdout is not None
    assert process.stderr is not None
    digest = stream_sha256(process.stdout)
    stderr = process.stderr.read().decode("utf-8", errors="replace").strip()
    returncode = process.wait()
    if returncode != 0:
        raise PromotionError(f"Could not decompress zstd archive {archive}: {stderr or returncode}")
    return digest


def matching_tar_sha256(gzip_archive: Path, zstd_archive: Path) -> str:
    gzip_digest = gzip_tar_sha256(gzip_archive)
    zstd_digest = zstd_tar_sha256(zstd_archive)
    if gzip_digest != zstd_digest:
        raise PromotionError(
            f"Gzip and zstd archives do not contain the same tar payload: {gzip_digest} != {zstd_digest}"
        )
    return gzip_digest


def validate_promotion_provenance(lock: dict[str, Any]) -> None:
    deps_lock = Path(__file__).with_name("manylinux-deps.lock")
    rows = [
        line.split("\t")
        for line in deps_lock.read_text(encoding="utf-8").splitlines()
        if line and not line.startswith("#") and line.startswith("curl\t")
    ]
    if len(rows) != 1 or len(rows[0]) != 5:
        raise PromotionError(f"Expected one valid curl row in {deps_lock}")
    _, version, _filename, source_sha256, source_url = rows[0]
    expect_fields(
        lock,
        {
            "curl_version": version,
            "curl_source_sha256": source_sha256,
            "curl_source_url": source_url,
        },
        "Windows source promotion curl provenance",
    )
    repository_root = Path(__file__).resolve().parent.parent
    license_path = (repository_root / str(lock.get("curl_license_path", ""))).resolve()
    try:
        license_path.relative_to(repository_root)
    except ValueError as exc:
        raise PromotionError("Windows source promotion curl license path escapes the repository") from exc
    require_file(license_path)
    if sha256(license_path) != lock.get("curl_license_sha256"):
        raise PromotionError("Windows source promotion curl license hash does not match the repository notice")


def load_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8-sig"))
    except (OSError, json.JSONDecodeError) as exc:
        raise PromotionError(f"Could not read JSON {path}: {exc}") from exc


def require_file(path: Path) -> Path:
    if not path.is_file():
        raise PromotionError(f"Required file is missing: {path}")
    return path


def validate_checksum(archive: Path) -> str:
    checksum = require_file(Path(str(archive) + ".sha256"))
    fields = checksum.read_text(encoding="ascii").split()
    actual = sha256(archive)
    if len(fields) != 2 or fields[0].lower() != actual or fields[1] != archive.name:
        raise PromotionError(f"Checksum sidecar does not match archive bytes/name: {checksum}")
    return actual


def embedded_manifest(archive: Path) -> dict[str, Any]:
    try:
        with tarfile.open(archive, "r:gz") as bundle:
            member = next(
                (item for item in bundle.getmembers() if item.name.lstrip("./") == MANIFEST_NAME),
                None,
            )
            if member is None:
                raise PromotionError(f"Archive does not contain {MANIFEST_NAME}: {archive}")
            stream = bundle.extractfile(member)
            if stream is None:
                raise PromotionError(f"Could not read embedded {MANIFEST_NAME}: {archive}")
            return json.loads(stream.read().decode("utf-8-sig"))
    except (tarfile.TarError, OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise PromotionError(f"Could not inspect {archive}: {exc}") from exc


def expect_fields(record: Any, expected: dict[str, Any], label: str) -> None:
    if not isinstance(record, dict):
        raise PromotionError(f"{label} must be a JSON object")
    mismatches = [
        f"{key}: expected {value!r}, got {record.get(key)!r}"
        for key, value in expected.items()
        if record.get(key) != value
    ]
    if mismatches:
        raise PromotionError(f"{label} identity mismatch: " + "; ".join(mismatches))


def stage_files(source: Path, output: Path) -> None:
    output.mkdir(parents=True, exist_ok=True)
    for name in (SOURCE_ARCHIVE, SOURCE_ARCHIVE + ".sha256", RUNNER_ARCHIVE, RUNNER_ARCHIVE + ".sha256"):
        shutil.copy2(require_file(source / name), output / name)


def stage_source_evidence(
    output: Path,
    source_evidence: Path,
    comparison_evidence: Path,
    reproducibility_evidence: Path,
    qualification_evidence: Path,
) -> None:
    for source, name in (
        (source_evidence, SOURCE_EVIDENCE_NAME),
        (comparison_evidence, COMPARISON_EVIDENCE_NAME),
        (reproducibility_evidence, REPRODUCIBILITY_EVIDENCE_NAME),
        (qualification_evidence, QUALIFICATION_EVIDENCE_NAME),
    ):
        shutil.copy2(require_file(source), output / name)


def select_stock(args: argparse.Namespace, lock: dict[str, Any]) -> dict[str, Any]:
    source = Path(args.stock_dir)
    gzip_archive = require_file(source / SOURCE_ARCHIVE)
    runner_archive = require_file(source / RUNNER_ARCHIVE)
    gzip_sha = validate_checksum(gzip_archive)
    runner_sha = validate_checksum(runner_archive)
    tar_sha = matching_tar_sha256(gzip_archive, runner_archive)
    manifest = embedded_manifest(gzip_archive)
    expect_fields(
        manifest,
        {
            "artifact": "featool-octave-runtime-win-x64",
            "octave_version": args.octave_version,
            "platform": "win-x64",
            "profile": "headless-cli-featool",
        },
        "stock Windows headless manifest",
    )
    stage_files(source, Path(args.output_dir))
    return {
        "format_version": 1,
        "mode": "stock",
        "octave_version": args.octave_version,
        "profile": "headless-cli-featool",
        "archive_gzip_sha256": gzip_sha,
        "archive_zstd_sha256": runner_sha,
        "archive_tar_sha256": tar_sha,
        "source_promotion_version": lock["octave_version"],
    }


def select_source(args: argparse.Namespace, lock: dict[str, Any]) -> dict[str, Any]:
    if args.octave_version != SOURCE_VERSION or lock.get("octave_version") != SOURCE_VERSION:
        raise PromotionError("Source promotion is restricted to GNU Octave 11.3.0")
    for value, label in (
        (args.source_dir, "--source-dir"),
        (args.qualification_evidence, "--qualification-evidence"),
        (args.reproducibility_evidence, "--reproducibility-evidence"),
        (args.comparison_evidence, "--comparison-evidence"),
    ):
        if not value:
            raise PromotionError(f"{label} is required for source promotion")

    source = Path(args.source_dir)
    manifest_path = require_file(source / MANIFEST_NAME)
    source_evidence_path = require_file(source / SOURCE_EVIDENCE_NAME)
    gzip_archive = require_file(source / SOURCE_ARCHIVE)
    runner_archive = require_file(source / RUNNER_ARCHIVE)
    qualification_path = require_file(Path(args.qualification_evidence))
    reproducibility_path = require_file(Path(args.reproducibility_evidence))
    comparison_path = require_file(Path(args.comparison_evidence))

    manifest_sha = sha256(manifest_path)
    gzip_sha = validate_checksum(gzip_archive)
    runner_sha = validate_checksum(runner_archive)
    tar_sha = matching_tar_sha256(gzip_archive, runner_archive)
    standalone_manifest = load_json(manifest_path)
    archive_manifest = embedded_manifest(gzip_archive)
    if archive_manifest != standalone_manifest:
        raise PromotionError("Standalone and gzip-embedded runtime manifests differ")

    expected_identity = {
        "artifact": "featool-octave-runtime-win-x64",
        "octave_version": SOURCE_VERSION,
        "platform": "win-x64",
        "profile": lock["profile"],
        "build_kind": lock["build_kind"],
        "curl_mode": lock["curl_mode"],
        "curl_version": lock["curl_version"],
        "curl_source_sha256": lock["curl_source_sha256"],
        "fft_backend": lock["fft_backend"],
        "octave_source_sha256": lock["octave_source_sha256"],
        "toolchain_distribution_sha256": lock["toolchain_distribution_sha256"],
    }
    expect_fields(standalone_manifest, expected_identity, "source Windows headless manifest")
    if args.source_sha256.lower() != lock["octave_source_sha256"]:
        raise PromotionError("Release resolver source SHA-256 does not match the promoted source runtime")
    if args.toolchain_sha256.lower() != lock["toolchain_distribution_sha256"]:
        raise PromotionError("Release resolver Windows/toolchain SHA-256 does not match the promoted source runtime")

    actual_hashes = {
        "runtime_manifest_sha256": manifest_sha,
        "archive_gzip_sha256": gzip_sha,
        "archive_zstd_sha256": runner_sha,
        "archive_tar_sha256": tar_sha,
    }
    for key, actual in actual_hashes.items():
        if lock.get(key) != actual:
            raise PromotionError(f"Promoted {key} changed: expected {lock.get(key)}, got {actual}")

    source_evidence = load_json(source_evidence_path)
    expect_fields(
        source_evidence,
        {
            "variant": lock["variant"],
            "curl_mode": lock["curl_mode"],
            "fft_backend": lock["fft_backend"],
            "runtime_manifest_sha256": manifest_sha,
            "archive_gzip_sha256": gzip_sha,
            "archive_zstd_sha256": runner_sha,
            "qualification_eligible": True,
        },
        "source-build evidence",
    )

    comparison_rows = load_json(comparison_path)
    if not isinstance(comparison_rows, list):
        raise PromotionError("Source comparison evidence must be a JSON array")
    matches = [row for row in comparison_rows if row.get("variant") == lock["variant"]]
    if len(matches) != 1:
        raise PromotionError(f"Expected one comparison row for {lock['variant']}, found {len(matches)}")
    comparison = matches[0]
    expect_fields(
        comparison,
        {
            "curl_mode": lock["curl_mode"],
            "fft_backend": lock["fft_backend"],
            "runtime_manifest_sha256": manifest_sha,
            "archive_gzip_sha256": gzip_sha,
            "archive_zstd_sha256": runner_sha,
            "qualification_eligible": True,
            "reproducibility_checked": True,
        },
        "source comparison evidence",
    )

    reproducibility = load_json(reproducibility_path)
    expect_fields(
        reproducibility,
        {
            "variant": lock["variant"],
            "reproducibility_checked": True,
            "primary_manifest_sha256": manifest_sha,
            "repeat_manifest_sha256": manifest_sha,
        },
        "source reproducibility evidence",
    )

    qualification = load_json(qualification_path)
    expect_fields(
        qualification,
        {
            "variant": lock["variant"],
            "octave_version": SOURCE_VERSION,
            "build_kind": lock["build_kind"],
            "profile": lock["profile"],
            "curl_mode": lock["curl_mode"],
            "fft_backend": lock["fft_backend"],
            "runtime_manifest_sha256": manifest_sha,
            "installed_archive_sha256": runner_sha,
            "reproducibility_checked": True,
            "qualification_suite": lock["initial_selection_basis"]["qualification_suite"],
            "qualification": "pass",
            "promotion_eligible": True,
            "workflow_run_id": args.workflow_run_id,
            "workflow_sha": args.workflow_sha,
        },
        "minimal qualification evidence",
    )
    evidence_hashes = {
        "source_build_evidence_sha256": sha256(source_evidence_path),
        "comparison_evidence_sha256": sha256(comparison_path),
        "reproducibility_evidence_sha256": sha256(reproducibility_path),
    }
    for key, actual in evidence_hashes.items():
        if qualification.get(key) != actual:
            raise PromotionError(f"Minimal qualification {key} does not match the consumed evidence")

    output = Path(args.output_dir)
    stage_files(source, output)
    stage_source_evidence(
        output,
        source_evidence_path,
        comparison_path,
        reproducibility_path,
        qualification_path,
    )
    return {
        "format_version": 1,
        "mode": "source",
        "octave_version": SOURCE_VERSION,
        "variant": lock["variant"],
        "build_kind": lock["build_kind"],
        "profile": lock["profile"],
        "curl_mode": lock["curl_mode"],
        "curl_version": lock["curl_version"],
        "curl_source_url": lock["curl_source_url"],
        "curl_source_sha256": lock["curl_source_sha256"],
        "curl_license_sha256": lock["curl_license_sha256"],
        "fft_backend": lock["fft_backend"],
        "octave_source_sha256": lock["octave_source_sha256"],
        "toolchain_distribution_sha256": lock["toolchain_distribution_sha256"],
        **actual_hashes,
        **evidence_hashes,
        "qualification_evidence_sha256": sha256(qualification_path),
        "qualification_suite": lock["initial_selection_basis"]["qualification_suite"],
        "qualification": "pass",
        "reproducibility_checked": True,
        "promotion_eligible": True,
        "qualification_workflow_run_id": args.workflow_run_id,
        "workflow_sha": args.workflow_sha,
        "initial_selection_basis": lock["initial_selection_basis"],
    }


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--lock", required=True)
    parser.add_argument("--octave-version", required=True)
    parser.add_argument("--source-sha256", required=True)
    parser.add_argument("--toolchain-sha256", required=True)
    parser.add_argument("--workflow-run-id", required=True)
    parser.add_argument("--workflow-sha", required=True)
    parser.add_argument("--stock-dir", required=True)
    parser.add_argument("--source-dir")
    parser.add_argument("--qualification-evidence")
    parser.add_argument("--reproducibility-evidence")
    parser.add_argument("--comparison-evidence")
    parser.add_argument("--output-dir", required=True)
    return parser


def main() -> int:
    args = build_parser().parse_args()
    try:
        lock = load_json(Path(args.lock))
        if not isinstance(lock, dict):
            raise PromotionError("Windows source promotion lock must be a JSON object")
        if lock.get("format_version") != 1:
            raise PromotionError("Unsupported Windows source promotion lock format")
        if lock.get("octave_version") != SOURCE_VERSION:
            raise PromotionError(
                f"Windows source promotion lock version must remain {SOURCE_VERSION}, got {lock.get('octave_version')!r}"
            )
        output = Path(args.output_dir)
        if output.exists():
            shutil.rmtree(output)
        if args.octave_version == SOURCE_VERSION:
            validate_promotion_provenance(lock)
            receipt = select_source(args, lock)
        else:
            receipt = select_stock(args, lock)
        output.mkdir(parents=True, exist_ok=True)
        (output / SELECTION_RECEIPT_NAME).write_text(
            json.dumps(receipt, indent=2, sort_keys=True) + "\n", encoding="utf-8"
        )
        print(json.dumps(receipt, sort_keys=True))
        return 0
    except (PromotionError, KeyError, OSError, ValueError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
