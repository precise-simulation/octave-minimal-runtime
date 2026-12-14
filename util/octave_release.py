#!/usr/bin/env python3
"""Resolve signed GNU Octave inputs and publish resumable runtime releases."""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import gzip
import hashlib
from html.parser import HTMLParser
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.parse import quote
from urllib.request import Request, urlopen


DOWNLOAD_PAGE = "https://octave.org/download"
GNU_ROOT = "https://ftp.gnu.org/gnu/octave"
GNU_WINDOWS = f"{GNU_ROOT}/windows"
GNU_KEYRING = "https://ftp.gnu.org/gnu/gnu-keyring.gpg"
OCTAVE_VERSION_RE = re.compile(r"^\d+\.\d+\.\d+$")
DOWNSTREAM_TAG_RE = re.compile(r"^v(?P<version>\d+\.\d+\.\d+)-(?P<revision>\d+)$")
PUSH_TAG_RE = re.compile(r"^v(?P<version>\d+\.\d+\.\d+)(?:-(?P<suffix>[A-Za-z][A-Za-z0-9.-]*|\d+))?$")
API_VERSION = "2022-11-28"
USER_AGENT = "octave-minimal-runtime-release/1.0"
WINDOWS_SOURCE_PROMOTION_VERSION = "11.3.0"
WINDOWS_SOURCE_EVIDENCE_FILES = {
    "source_build_evidence_sha256": "source-build-evidence.json",
    "comparison_evidence_sha256": "source-build-comparison.json",
    "reproducibility_evidence_sha256": "source-reproducibility-evidence.json",
    "qualification_evidence_sha256": "source-minimal-qualification-evidence.json",
}


class ReleaseError(RuntimeError):
    pass


class LinkParser(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.hrefs: set[str] = set()
        self.text: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        if tag.lower() == "a":
            href = dict(attrs).get("href")
            if href:
                self.hrefs.add(href.rsplit("/", 1)[-1])

    def handle_data(self, data: str) -> None:
        if data.strip():
            self.text.append(data.strip())


def append_summary(path: str | None, message: str) -> None:
    if path:
        with open(path, "a", encoding="utf-8", newline="\n") as stream:
            stream.write(message.rstrip() + "\n\n")
    print(message, file=sys.stderr)


def write_outputs(values: dict[str, str]) -> None:
    output_path = os.environ.get("GITHUB_OUTPUT")
    if output_path:
        with open(output_path, "a", encoding="utf-8", newline="\n") as stream:
            for key, value in values.items():
                stream.write(f"{key}={value}\n")
    for key, value in values.items():
        print(f"{key}={value}")


def http_request(
    url: str,
    *,
    token: str | None = None,
    accept: str = "application/vnd.github+json",
    timeout: int = 45,
) -> tuple[bytes, dict[str, str], int]:
    headers = {"User-Agent": USER_AGENT, "Accept": accept}
    if token:
        headers["Authorization"] = f"Bearer {token}"
        headers["X-GitHub-Api-Version"] = API_VERSION
    request = Request(url, headers=headers)
    try:
        with urlopen(request, timeout=timeout) as response:
            return response.read(), dict(response.headers.items()), response.status
    except HTTPError as exc:
        if exc.code in (404, 410):
            return b"", dict(exc.headers.items()), exc.code
        raise ReleaseError(f"HTTP {exc.code} while requesting {url}: {exc.reason}") from exc
    except (URLError, TimeoutError, OSError) as exc:
        raise ReleaseError(f"Network request failed for {url}: {exc}") from exc


def fetch_text(url: str) -> str:
    data, _, status = http_request(url, accept="text/html,application/xhtml+xml")
    if status != 200:
        raise ReleaseError(f"Unexpected HTTP {status} while requesting {url}")
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ReleaseError(f"The upstream page is not UTF-8: {url}") from exc


def github_json(
    repository: str,
    path: str,
    *,
    token: str,
    method: str = "GET",
    payload: dict[str, Any] | None = None,
) -> tuple[Any, dict[str, str], int]:
    url = f"https://api.github.com/repos/{repository}/{path.lstrip('/')}"
    headers = {
        "User-Agent": USER_AGENT,
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {token}",
        "X-GitHub-Api-Version": API_VERSION,
    }
    body = None if payload is None else json.dumps(payload).encode("utf-8")
    if body is not None:
        headers["Content-Type"] = "application/json"
    request = Request(url, data=body, headers=headers, method=method)
    try:
        with urlopen(request, timeout=60) as response:
            raw = response.read()
            return (json.loads(raw) if raw else None), dict(response.headers.items()), response.status
    except HTTPError as exc:
        if exc.code == 404:
            return None, dict(exc.headers.items()), 404
        detail = exc.read().decode("utf-8", errors="replace")
        raise ReleaseError(f"GitHub API {method} {path} returned HTTP {exc.code}: {detail}") from exc
    except (URLError, TimeoutError, OSError) as exc:
        raise ReleaseError(f"GitHub API request failed for {path}: {exc}") from exc


def published_releases(repository: str, token: str) -> list[dict[str, Any]]:
    releases: list[dict[str, Any]] = []
    page = 1
    while True:
        page_path = f"releases?per_page=100&page={page}"
        data, _, status = github_json(repository, page_path, token=token)
        if status != 200 or not isinstance(data, list):
            raise ReleaseError(f"Could not read published releases from GitHub (page {page})")
        releases.extend(data)
        if len(data) < 100:
            return releases
        page += 1


def highest_published_version(repository: str, token: str) -> tuple[str | None, str | None]:
    versions: list[tuple[tuple[int, ...], str, str]] = []
    for release in published_releases(repository, token):
        if release.get("draft") or release.get("prerelease"):
            continue
        tag = release.get("tag_name")
        if not isinstance(tag, str):
            continue
        match = DOWNSTREAM_TAG_RE.fullmatch(tag)
        if match:
            version = match.group("version")
            versions.append((tuple(int(part) for part in version.split(".")), version, tag))
    if not versions:
        return None, None
    _, version, tag = max(versions)
    return version, tag


def parse_latest_stable() -> str:
    page = fetch_text(DOWNLOAD_PAGE)
    parser = LinkParser()
    parser.feed(page)
    text = " ".join([*parser.text, page])
    match = re.search(
        r"GNU\s+Octave\s+(\d+\.\d+\.\d+)\s+is\s+(?:the\s+)?latest\s+stable\s+release",
        text,
        re.IGNORECASE,
    )
    if not match:
        raise ReleaseError("Could not parse the latest stable Octave version from octave.org/download")
    return match.group(1)


def parse_listing(url: str) -> set[str]:
    parser = LinkParser()
    parser.feed(fetch_text(url))
    return parser.hrefs


def download_file(url: str, destination: Path) -> tuple[str, int] | None:
    request = Request(url, headers={"User-Agent": USER_AGENT})
    digest = hashlib.sha256()
    total = 0
    try:
        with urlopen(request, timeout=120) as response, destination.open("wb") as output:
            while chunk := response.read(1024 * 1024):
                digest.update(chunk)
                output.write(chunk)
                total += len(chunk)
        return digest.hexdigest(), total
    except HTTPError as exc:
        if destination.exists():
            destination.unlink()
        if exc.code in (404, 410):
            return None
        raise ReleaseError(f"HTTP {exc.code} while downloading {url}: {exc.reason}") from exc
    except (URLError, TimeoutError, OSError) as exc:
        if destination.exists():
            destination.unlink()
        raise ReleaseError(f"Download failed for {url}: {exc}") from exc


def approved_signers() -> set[str]:
    path = Path(__file__).with_name("octave-release-signers.txt")
    if not path.is_file():
        raise ReleaseError(f"Repository-controlled signer allowlist is missing: {path}")
    signers = {
        line.strip().upper()
        for line in path.read_text(encoding="utf-8").splitlines()
        if line.strip() and not line.lstrip().startswith("#")
    }
    if not signers or any(not re.fullmatch(r"[0-9A-F]{16,40}", item) for item in signers):
        raise ReleaseError(f"Signer allowlist has no valid OpenPGP key IDs: {path}")
    return signers


def file_sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        while chunk := stream.read(1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


def stream_sha256(stream: Any) -> str:
    digest = hashlib.sha256()
    while chunk := stream.read(1024 * 1024):
        digest.update(chunk)
    return digest.hexdigest()


def gzip_tar_sha256(archive: Path) -> str:
    try:
        with gzip.open(archive, "rb") as stream:
            return stream_sha256(stream)
    except OSError as exc:
        raise ReleaseError(f"Could not decompress gzip archive {archive}: {exc}") from exc


def zstd_tar_sha256(archive: Path) -> str:
    zstd = shutil.which("zstd") or shutil.which("zstd.exe")
    if not zstd:
        raise ReleaseError("zstd is required to validate headless runner archive payloads")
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
        raise ReleaseError(f"Could not decompress zstd archive {archive}: {stderr or returncode}")
    return digest


def matching_tar_sha256(gzip_archive: Path, zstd_archive: Path) -> str:
    gzip_digest = gzip_tar_sha256(gzip_archive)
    zstd_digest = zstd_tar_sha256(zstd_archive)
    if gzip_digest != zstd_digest:
        raise ReleaseError(
            f"Gzip and zstd archives do not contain the same tar payload: {gzip_digest} != {zstd_digest}"
        )
    return gzip_digest


def archive_runtime_manifest(archive: Path) -> dict[str, Any]:
    try:
        with tarfile.open(archive, "r:gz") as bundle:
            member = next(
                (item for item in bundle.getmembers() if item.name.lstrip("./") == "runtime-manifest.json"),
                None,
            )
            if member is None:
                raise ReleaseError(f"Runtime archive has no runtime-manifest.json: {archive}")
            stream = bundle.extractfile(member)
            if stream is None:
                raise ReleaseError(f"Could not read runtime-manifest.json from {archive}")
            manifest = json.loads(stream.read().decode("utf-8-sig"))
            if not isinstance(manifest, dict):
                raise ReleaseError(f"runtime-manifest.json is not a JSON object in {archive}")
            return manifest
    except (tarfile.TarError, OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ReleaseError(f"Could not inspect runtime manifest in {archive}: {exc}") from exc


def require_manifest_identity(manifest: Any, expected: dict[str, Any], label: str) -> None:
    if not isinstance(manifest, dict):
        raise ReleaseError(f"{label} must be a JSON object")
    mismatches = [
        f"{key}: expected {value!r}, got {manifest.get(key)!r}"
        for key, value in expected.items()
        if manifest.get(key) != value
    ]
    if mismatches:
        raise ReleaseError(f"{label} identity mismatch: " + "; ".join(mismatches))


def validate_windows_promotion_provenance(promotion: dict[str, Any]) -> Path:
    deps_lock = Path(__file__).with_name("manylinux-deps.lock")
    rows = [
        line.split("\t")
        for line in deps_lock.read_text(encoding="utf-8").splitlines()
        if line and not line.startswith("#") and line.startswith("curl\t")
    ]
    if len(rows) != 1 or len(rows[0]) != 5:
        raise ReleaseError(f"Expected one valid curl row in {deps_lock}")
    _, version, _filename, source_sha256, source_url = rows[0]
    require_manifest_identity(
        promotion,
        {
            "curl_version": version,
            "curl_source_sha256": source_sha256,
            "curl_source_url": source_url,
        },
        "Windows source promotion curl provenance",
    )
    repository_root = Path(__file__).resolve().parent.parent
    license_path = (repository_root / str(promotion.get("curl_license_path", ""))).resolve()
    try:
        license_path.relative_to(repository_root)
    except ValueError as exc:
        raise ReleaseError("Windows source promotion curl license path escapes the repository") from exc
    if not license_path.is_file():
        raise ReleaseError(f"Windows source promotion curl license notice is missing: {license_path}")
    if file_sha256(license_path) != promotion.get("curl_license_sha256"):
        raise ReleaseError("Windows source promotion curl license hash does not match the repository notice")
    return license_path


def verify_signature(
    archive: Path,
    signature: Path,
    keyring: Path,
    gnupg_home: Path,
    signers: set[str],
) -> str:
    gnupg_home.mkdir(mode=0o700)
    import_result = subprocess.run(
        ["gpg", "--batch", "--homedir", str(gnupg_home), "--import", str(keyring)],
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        check=False,
    )
    if import_result.returncode != 0:
        raise ReleaseError(f"Could not import the official GNU keyring: {import_result.stdout.strip()}")
    verify_result = subprocess.run(
        [
            "gpg", "--batch", "--homedir", str(gnupg_home), "--status-fd", "1",
            "--verify", str(signature), str(archive),
        ],
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    status_lines = [line for line in verify_result.stdout.splitlines() if line.startswith("[GNUPG:]")]
    valid = [line.split() for line in status_lines if line.startswith("[GNUPG:] VALIDSIG ")]
    if verify_result.returncode != 0 or len(valid) != 1:
        detail = (verify_result.stderr + "\n" + verify_result.stdout).strip()
        raise ReleaseError(f"OpenPGP signature verification failed for {archive.name}: {detail}")
    fields = valid[0]
    signer_fingerprint = fields[2].upper()
    primary_fingerprint = fields[-1].upper() if len(fields) > 11 else signer_fingerprint
    accepted = any(
        primary_fingerprint.endswith(allowed) or signer_fingerprint.endswith(allowed)
        for allowed in signers
    )
    if not accepted:
        raise ReleaseError(
            f"Signature for {archive.name} came from an unapproved key "
            f"(primary fingerprint {primary_fingerprint})"
        )
    return primary_fingerprint


def resolve_inputs(args: argparse.Namespace) -> int:
    token = args.token or os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if not token:
        raise ReleaseError("GitHub token is required to inspect published downstream releases")
    version = args.version
    tag = args.tag or ""
    if args.mode == "tag":
        match = PUSH_TAG_RE.fullmatch(tag)
        if not match:
            raise ReleaseError(
                f"Tag {tag!r} must use v<upstream-version>-<revision> or a prerelease suffix"
            )
        version = match.group("version")
        existing, _, existing_status = github_json(
            args.repository,
            f"releases/tags/{quote(tag, safe='')}",
            token=token,
        )
        if existing_status == 200 and isinstance(existing, dict) and not existing.get("draft"):
            existing_url = existing.get("html_url") or f"https://github.com/{args.repository}/releases/tag/{tag}"
            append_summary(
                args.summary,
                f"## Runtime release already published\n\n"
                f"Release [`{tag}`]({existing_url}) "
                "is already published. No rebuild was started.",
            )
            write_outputs({"proceed": "false", "publish": "false", "state": "already_published"})
            return 0
    else:
        version = parse_latest_stable()
        tag = f"v{version}-1"
        if args.publish:
            default_ref = f"refs/heads/{args.default_branch}"
            if args.ref != default_ref:
                raise ReleaseError(
                    f"Manual publishing is restricted to the default branch ({args.default_branch}); "
                    f"this run uses {args.ref}"
                )
            current, current_tag = highest_published_version(args.repository, token)
            if current and tuple(map(int, version.split("."))) <= tuple(map(int, current.split("."))):
                append_summary(
                    args.summary,
                    f"## Runtime release skipped\n\nGNU Octave **{version}** is already covered by "
                    f"published downstream release [`{current_tag}`](https://github.com/{args.repository}/releases/tag/{current_tag}) "
                    f"(highest published upstream version: {current}).",
                )
                write_outputs({"proceed": "false", "publish": "false", "state": "up_to_date"})
                return 0

    if not OCTAVE_VERSION_RE.fullmatch(version or ""):
        raise ReleaseError(f"Invalid GNU Octave version: {version!r}")

    source_archive = f"octave-{version}.tar.xz"
    windows_archive = f"octave-{version}-w64.7z"
    source_url = f"{GNU_ROOT}/{source_archive}"
    source_sig_url = source_url + ".sig"
    windows_url = f"{GNU_WINDOWS}/{windows_archive}"
    windows_sig_url = windows_url + ".sig"

    try:
        source_files = parse_listing(GNU_ROOT)
        windows_files = parse_listing(GNU_WINDOWS)
    except ReleaseError:
        raise
    absent: list[str] = []
    for filename, listing in (
        (source_archive, source_files),
        (source_archive + ".sig", source_files),
        (windows_archive, windows_files),
        (windows_archive + ".sig", windows_files),
    ):
        if filename not in listing:
            absent.append(filename)
    if absent:
        append_summary(
            args.summary,
            f"## Runtime build waiting for upstream files\n\nGNU Octave **{version}** is the selected stable release, "
            f"but these expected files are not on the official GNU archive yet: {', '.join(f'`{name}`' for name in absent)}. "
            "No platform builds were started. Retry this workflow after GNU publishes the files and signatures.",
        )
        write_outputs({"proceed": "false", "publish": "false", "state": "not_ready"})
        return 0

    gpg = shutil.which("gpg")
    if not gpg:
        raise ReleaseError("GnuPG is required to verify upstream signatures")

    with tempfile.TemporaryDirectory(prefix="octave-release-inputs-") as temporary:
        work = Path(temporary)
        keyring_path = work / "gnu-keyring.gpg"
        downloaded = download_file(GNU_KEYRING, keyring_path)
        if downloaded is None:
            raise ReleaseError("The official GNU OpenPGP keyring is not available")

        source_path = work / source_archive
        source_sig_path = work / f"{source_archive}.sig"
        windows_path = work / windows_archive
        windows_sig_path = work / f"{windows_archive}.sig"
        source_result = download_file(source_url, source_path)
        source_sig_result = download_file(source_sig_url, source_sig_path)
        windows_result = download_file(windows_url, windows_path)
        windows_sig_result = download_file(windows_sig_url, windows_sig_path)
        missing = [
            filename
            for filename, result in (
                (source_archive, source_result),
                (source_archive + ".sig", source_sig_result),
                (windows_archive, windows_result),
                (windows_archive + ".sig", windows_sig_result),
            )
            if result is None
        ]
        if missing:
            append_summary(
                args.summary,
                f"## Runtime build waiting for upstream files\n\nGNU Octave **{version}** is selected, "
                f"but these files returned 404: {', '.join(f'`{name}`' for name in missing)}. "
                "No platform builds were started. Retry after the upstream files are published.",
            )
            write_outputs({"proceed": "false", "publish": "false", "state": "not_ready"})
            return 0

        signers = approved_signers()
        source_signer = verify_signature(
            source_path, source_sig_path, keyring_path, work / "gpg-source", signers
        )
        windows_signer = verify_signature(
            windows_path, windows_sig_path, keyring_path, work / "gpg-windows", signers
        )

        metadata = {
            "format_version": 1,
            "octave_version": version,
            "tag": tag,
            "publish": args.mode == "tag" or bool(args.publish),
            "source_archive": source_archive,
            "source_url": source_url,
            "source_signature_url": source_sig_url,
            "source_sha256": source_result[0],
            "source_size": source_result[1],
            "source_signer_fingerprint": source_signer,
            "windows_archive": windows_archive,
            "windows_url": windows_url,
            "windows_signature_url": windows_sig_url,
            "windows_sha256": windows_result[0],
            "windows_size": windows_result[1],
            "windows_signer_fingerprint": windows_signer,
            "workflow_sha": args.workflow_sha,
            "workflow_run_url": args.run_url,
            "resolver": args.mode,
        }
        Path(args.metadata).write_text(json.dumps(metadata, indent=2, sort_keys=True) + "\n", encoding="utf-8")

    publish = args.mode == "tag" or bool(args.publish)
    append_summary(
        args.summary,
        f"## Runtime inputs verified\n\n"
        f"- GNU Octave: **{version}**\n"
        f"- Downstream tag: `{tag}`\n"
        f"- Source archive: `{source_archive}` (`{metadata['source_sha256']}`)\n"
        f"- Windows archive: `{windows_archive}` (`{metadata['windows_sha256']}`)\n"
        f"- Source signer fingerprint: `{metadata['source_signer_fingerprint']}`\n"
        f"- Windows signer fingerprint: `{metadata['windows_signer_fingerprint']}`\n"
        f"- Workflow commit: `{args.workflow_sha}`\n"
        f"- Mode: {'publish' if publish else 'build only'}",
    )
    write_outputs(
        {
            "proceed": "true",
            "publish": "true" if publish else "false",
            "state": "ready",
            "octave_version": version,
            "tag": tag,
            "source_archive": source_archive,
            "source_url": source_url,
            "source_sha256": metadata["source_sha256"],
            "windows_archive": windows_archive,
            "windows_url": windows_url,
            "windows_sha256": metadata["windows_sha256"],
        }
    )
    return 0


def parse_asset_files(root: Path, release_metadata: dict[str, Any]) -> list[Path]:
    version = str(release_metadata["octave_version"])
    platforms = (
        ("windows", "win-x64", None),
        ("linux", "linux-x64", "linux-x64"),
        ("macos-arm64", "macos-arm64", "macos-arm64"),
        ("macos-x64", "macos-x64", "macos-x86_64"),
    )
    profiles = (
        ("headless", "headless-cli-featool"),
        ("qt", "featool-qt-graphics"),
    )
    metadata_path = root / "release-metadata.json"
    windows_selection = root / "windows-headless" / "windows-headless-selection.json"
    paths = [metadata_path, windows_selection]
    packages = []
    runner_packages = []
    for directory, platform, manifest_platform in platforms:
        for suffix, profile in profiles:
            base = root / f"{directory}-{suffix}" / f"featool-octave-runtime-{platform}-{suffix}"
            archive = base.with_suffix(".tar.gz")
            checksum = base.with_suffix(".tar.gz.sha256")
            paths.extend((archive, checksum))
            if suffix == "headless":
                runner_archive = base.with_name(base.name + "-runner.tar.zst")
                runner_checksum = base.with_name(base.name + "-runner.tar.zst.sha256")
                paths.extend((runner_archive, runner_checksum))
                runner_packages.append((platform, runner_archive, runner_checksum))
            manifest_path = base.with_suffix(".manifest.json") if manifest_platform else None
            if manifest_path:
                paths.append(manifest_path)
            packages.append((archive, checksum, manifest_path, manifest_platform, profile))

    missing = [str(path) for path in paths if not path.is_file()]
    if missing:
        raise ReleaseError("Required release artifacts are missing: " + ", ".join(missing))

    try:
        selection = json.loads(windows_selection.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise ReleaseError(f"Could not read Windows headless selection receipt {windows_selection}: {exc}") from exc
    try:
        published_metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise ReleaseError(f"Could not read release metadata asset {metadata_path}: {exc}") from exc
    if not isinstance(published_metadata, dict):
        raise ReleaseError(f"Release metadata asset must be a JSON object: {metadata_path}")
    for key, value in release_metadata.items():
        if published_metadata.get(key) != value:
            raise ReleaseError(f"Release metadata asset changed verified resolver field {key!r}")
    if published_metadata.get("windows_headless_selection") != selection:
        raise ReleaseError("Release metadata asset does not contain the exact Windows headless selection receipt")

    promotion_path = Path(__file__).with_name("windows-source-promotion.json")
    try:
        promotion = json.loads(promotion_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise ReleaseError(f"Could not read Windows source promotion lock {promotion_path}: {exc}") from exc
    if not isinstance(promotion, dict):
        raise ReleaseError(f"Windows source promotion lock must be a JSON object: {promotion_path}")
    if promotion.get("octave_version") != WINDOWS_SOURCE_PROMOTION_VERSION:
        raise ReleaseError(
            "Windows source promotion lock version must remain "
            f"{WINDOWS_SOURCE_PROMOTION_VERSION}, got {promotion.get('octave_version')!r}"
        )

    windows_headless_archive = root / "windows-headless" / "featool-octave-runtime-win-x64-headless.tar.gz"
    windows_headless_runner = root / "windows-headless" / "featool-octave-runtime-win-x64-headless-runner.tar.zst"
    windows_qt_archive = root / "windows-qt" / "featool-octave-runtime-win-x64-qt.tar.gz"
    headless_manifest = archive_runtime_manifest(windows_headless_archive)
    qt_manifest = archive_runtime_manifest(windows_qt_archive)
    windows_headless_tar_sha256 = matching_tar_sha256(windows_headless_archive, windows_headless_runner)
    require_manifest_identity(
        qt_manifest,
        {
            "artifact": "featool-octave-runtime-win-x64",
            "octave_version": version,
            "platform": "win-x64",
            "profile": "featool-qt-graphics",
            "source_distribution": f"octave-{version}-w64",
        },
        "Windows Qt runtime manifest",
    )

    common_selection = {
        "format_version": 1,
        "octave_version": version,
        "archive_gzip_sha256": file_sha256(windows_headless_archive),
        "archive_zstd_sha256": file_sha256(windows_headless_runner),
        "archive_tar_sha256": windows_headless_tar_sha256,
    }
    require_manifest_identity(selection, common_selection, "Windows headless selection receipt")

    if version == WINDOWS_SOURCE_PROMOTION_VERSION:
        curl_license_path = validate_windows_promotion_provenance(promotion)
        qualification_run_id = str(release_metadata.get("workflow_run_url", "")).rstrip("/").rsplit("/", 1)[-1]
        require_manifest_identity(
            selection,
            {
                "mode": "source",
                "variant": promotion["variant"],
                "build_kind": promotion["build_kind"],
                "profile": promotion["profile"],
                "curl_mode": promotion["curl_mode"],
                "curl_version": promotion["curl_version"],
                "curl_source_url": promotion["curl_source_url"],
                "curl_source_sha256": promotion["curl_source_sha256"],
                "curl_license_sha256": promotion["curl_license_sha256"],
                "fft_backend": promotion["fft_backend"],
                "octave_source_sha256": release_metadata["source_sha256"],
                "toolchain_distribution_sha256": release_metadata["windows_sha256"],
                "runtime_manifest_sha256": promotion["runtime_manifest_sha256"],
                "archive_gzip_sha256": promotion["archive_gzip_sha256"],
                "archive_zstd_sha256": promotion["archive_zstd_sha256"],
                "archive_tar_sha256": promotion["archive_tar_sha256"],
                "qualification_suite": promotion["initial_selection_basis"]["qualification_suite"],
                "qualification": "pass",
                "reproducibility_checked": True,
                "promotion_eligible": True,
                "qualification_workflow_run_id": qualification_run_id,
                "workflow_sha": release_metadata["workflow_sha"],
                "initial_selection_basis": promotion["initial_selection_basis"],
            },
            "promoted Windows headless selection receipt",
        )
        source_evidence_paths = []
        for field, filename in WINDOWS_SOURCE_EVIDENCE_FILES.items():
            evidence_path = root / "windows-headless" / filename
            if not evidence_path.is_file():
                raise ReleaseError(f"Required Windows source promotion evidence is missing: {evidence_path}")
            actual = file_sha256(evidence_path)
            if selection.get(field) != actual:
                raise ReleaseError(
                    f"Windows headless selection {field} does not match staged evidence: "
                    f"expected {actual}, got {selection.get(field)!r}"
                )
            source_evidence_paths.append(evidence_path)
        paths.extend(source_evidence_paths)
        paths.append(curl_license_path)
        require_manifest_identity(
            headless_manifest,
            {
                "artifact": "featool-octave-runtime-win-x64",
                "octave_version": version,
                "platform": "win-x64",
                "profile": promotion["profile"],
                "build_kind": promotion["build_kind"],
                "curl_mode": promotion["curl_mode"],
                "curl_version": promotion["curl_version"],
                "curl_source_sha256": promotion["curl_source_sha256"],
                "fft_backend": promotion["fft_backend"],
                "octave_source_sha256": release_metadata["source_sha256"],
                "toolchain_distribution_sha256": release_metadata["windows_sha256"],
            },
            "promoted Windows headless runtime manifest",
        )
    else:
        require_manifest_identity(
            selection,
            {
                "mode": "stock",
                "profile": "headless-cli-featool",
                "source_promotion_version": promotion["octave_version"],
            },
            "stock Windows headless selection receipt",
        )
        require_manifest_identity(
            headless_manifest,
            {
                "artifact": "featool-octave-runtime-win-x64",
                "octave_version": version,
                "platform": "win-x64",
                "profile": "headless-cli-featool",
                "source_distribution": f"octave-{version}-w64",
            },
            "stock Windows headless runtime manifest",
        )

    for archive, checksum, manifest_path, platform, profile in packages:
        fields = checksum.read_text(encoding="ascii").split()
        if len(fields) != 2 or fields[0].lower() != file_sha256(archive) or fields[1] != archive.name:
            raise ReleaseError(f"Archive checksum file does not match its name and bytes: {checksum}")
        if manifest_path is None:
            continue
        try:
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            raise ReleaseError(f"Could not read runtime manifest {manifest_path}: {exc}") from exc
        identity = {
            "artifact": f"featool-octave-runtime-{platform}",
            "octave_version": version,
            "platform": platform,
            "profile": profile,
        }
        require_manifest_identity(manifest, identity, f"Runtime manifest {manifest_path}")
        if platform.startswith("macos-"):
            layout = manifest.get("runtime_layout", {})
            if (
                manifest.get("architecture") != platform.removeprefix("macos-")
                or manifest.get("deployment_target") != "15.0"
                or manifest.get("observed_max_macos_minos") != "15.0"
                or manifest.get("signing") != "adhoc"
                or layout.get("mkoctfile") != "bin/mkoctfile"
                or layout.get("octave_config") != "bin/octave-config"
            ):
                raise ReleaseError(f"macOS manifest does not meet the deployment or MEX contract: {manifest_path}")
        elif platform == "linux-x64":
            glibc = str(manifest.get("abi_max_required", {}).get("GLIBC", ""))
            if (
                manifest.get("selected_glibc_baseline") != "2.35"
                or not re.fullmatch(r"[0-9]+[.][0-9]+", glibc)
                or tuple(map(int, glibc.split("."))) > (2, 35)
                or not str(manifest.get("build_image", "")).startswith("ubuntu:22.04@sha256:")
            ):
                raise ReleaseError(f"Linux manifest does not meet the glibc 2.35 contract: {manifest_path}")
    for platform, runner_archive, runner_checksum in runner_packages:
        fields = runner_checksum.read_text(encoding="ascii").split()
        if (
            len(fields) != 2
            or fields[0].lower() != file_sha256(runner_archive)
            or fields[1] != runner_archive.name
        ):
            raise ReleaseError(
                f"{platform} runner archive checksum file does not match its name and bytes: "
                f"{runner_checksum}"
            )
    return paths


def fetch_asset_digest(repository: str, asset: dict[str, Any], token: str) -> str:
    digest = asset.get("digest")
    if isinstance(digest, str) and digest.startswith("sha256:"):
        return digest.split(":", 1)[1].lower()
    url = asset.get("url")
    if not isinstance(url, str):
        raise ReleaseError(f"GitHub release asset has no API URL: {asset.get('name')}")
    headers = {
        "User-Agent": USER_AGENT,
        "Authorization": f"Bearer {token}",
        "Accept": "application/octet-stream",
        "X-GitHub-Api-Version": API_VERSION,
    }
    request = Request(url, headers=headers)
    digest_state = hashlib.sha256()
    try:
        with urlopen(request, timeout=120) as response:
            while chunk := response.read(1024 * 1024):
                digest_state.update(chunk)
    except (HTTPError, URLError, TimeoutError, OSError) as exc:
        raise ReleaseError(f"Could not verify existing release asset {asset.get('name')}: {exc}") from exc
    return digest_state.hexdigest()


def ensure_tag(repository: str, tag: str, commit: str, metadata: dict[str, Any], token: str) -> None:
    annotation = (
        f"GNU Octave runtime release {metadata['octave_version']}\n"
        f"upstream_version: {metadata['octave_version']}\n"
        f"source_sha256: {metadata['source_sha256']}\n"
        f"windows_sha256: {metadata['windows_sha256']}\n"
        f"workflow_sha: {metadata['workflow_sha']}\n"
    )
    ref_path = f"git/ref/tags/{quote(tag, safe='')}"
    ref, _, status = github_json(repository, ref_path, token=token)
    if status == 404:
        tag_object, _, _ = github_json(
            repository,
            "git/tags",
            token=token,
            method="POST",
            payload={
                "tag": tag,
                "message": annotation,
                "object": commit,
                "type": "commit",
                "tagger": {
                    "name": "GitHub Actions",
                    "email": "41898282+github-actions[bot]@users.noreply.github.com",
                    "date": datetime.now(timezone.utc).replace(microsecond=0).isoformat(),
                },
            },
        )
        created_ref, _, create_status = github_json(
            repository,
            "git/refs",
            token=token,
            method="POST",
            payload={"ref": f"refs/tags/{tag}", "sha": tag_object["sha"]},
        )
        if create_status in (200, 201):
            ref = created_ref
        else:
            ref, _, status = github_json(repository, ref_path, token=token)
            if status == 404:
                raise ReleaseError(f"Could not create annotated tag {tag}")
    obj = (ref or {}).get("object", {})
    if obj.get("type") != "tag":
        raise ReleaseError(f"Refusing to reuse non-annotated tag {tag}")
    tag_object, _, status = github_json(repository, f"git/tags/{obj.get('sha')}", token=token)
    if status != 200 or not isinstance(tag_object, dict):
        raise ReleaseError(f"Could not inspect annotated tag {tag}")
    if tag_object.get("message") != annotation:
        raise ReleaseError(f"Existing tag {tag} has different release inputs")
    target = tag_object.get("object", {})
    if target.get("type") != "commit" or target.get("sha") != commit:
        raise ReleaseError(f"Existing tag {tag} does not point to this run's workflow commit")


def tag_commit(repository: str, tag: str, token: str) -> str:
    ref, _, status = github_json(repository, f"git/ref/tags/{quote(tag, safe='')}", token=token)
    if status != 200 or not isinstance(ref, dict):
        raise ReleaseError(f"Tag ref does not exist: {tag}")
    obj = ref.get("object", {})
    if obj.get("type") == "commit":
        return str(obj.get("sha", ""))
    if obj.get("type") == "tag":
        tag_obj, _, status = github_json(repository, f"git/tags/{obj.get('sha')}", token=token)
        if status != 200 or not isinstance(tag_obj, dict):
            raise ReleaseError(f"Could not dereference tag {tag}")
        target = tag_obj.get("object", {})
        if target.get("type") != "commit":
            raise ReleaseError(f"Tag {tag} does not point directly to a commit")
        return str(target.get("sha", ""))
    raise ReleaseError(f"Tag {tag} has unsupported target type {obj.get('type')!r}")


def release_body(metadata: dict[str, Any], run_url: str, tag: str) -> str:
    windows_selection = metadata.get("windows_headless_selection", {})
    if windows_selection.get("mode") == "source":
        windows_note = (
            "Windows x64 headless uses the evidence-locked source-built "
            f"`{windows_selection.get('variant')}` runtime; Windows Qt remains stock-distribution based."
        )
    else:
        windows_note = "Windows x64 headless and Qt use the stock-distribution build path."
    return "\n".join(
        [
            f"GNU Octave {metadata['octave_version']} runtime packages.",
            "",
            "Both headless and Qt graphics profiles are available for Windows x64, Linux x64, "
            "macOS Apple Silicon, and macOS Intel. The standard packages use `.tar.gz`.",
            "All headless profiles also include `.tar.zst` runner packages for fast GitHub "
            "Actions setup.",
            windows_note,
            "",
            "Both Linux profiles require glibc 2.35. The Linux Qt profile also uses the host's "
            "OpenGL stack and C++ runtime.",
            "",
            f"Build and qualification run: {run_url}",
            f"Workflow commit: `{metadata['workflow_sha']}`",
            f"Source archive SHA-256: `{metadata['source_sha256']}`",
            f"Windows archive SHA-256: `{metadata['windows_sha256']}`",
            "",
            f"Release metadata is attached as `release-metadata.json`. Tag: `{tag}`.",
        ]
    )


def publish_release(args: argparse.Namespace) -> int:
    token = args.token or os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if not token:
        raise ReleaseError("A GitHub token is required to publish the release")
    metadata = json.loads(Path(args.metadata).read_text(encoding="utf-8"))
    tag = args.tag or str(metadata.get("tag", ""))
    commit = str(metadata.get("workflow_sha", ""))
    if not tag or not commit:
        raise ReleaseError("Release metadata must contain the tag and workflow commit SHA")
    if metadata.get("publish") is not True:
        raise ReleaseError("Build-only metadata cannot be used to publish a release")

    assets_root = Path(args.assets_root)
    paths = parse_asset_files(assets_root, metadata)
    metadata["windows_headless_selection"] = json.loads(
        (assets_root / "windows-headless" / "windows-headless-selection.json").read_text(encoding="utf-8")
    )
    release, _, status = github_json(
        args.repository, f"releases/tags/{quote(tag, safe='')}", token=token
    )
    if args.mode == "manual":
        covered_version, covered_tag = highest_published_version(args.repository, token)
        candidate = tuple(int(part) for part in str(metadata["octave_version"]).split("."))
        covered = tuple(int(part) for part in covered_version.split(".")) if covered_version else None
        if covered is not None and candidate <= covered:
            if isinstance(release, dict) and not release.get("draft"):
                existing_url = release.get("html_url") or (
                    f"https://github.com/{args.repository}/releases/tag/{tag}"
                )
                append_summary(
                    args.summary,
                    f"## Runtime release already published\n\n"
                    f"Release {tag} is already published at {existing_url}. "
                    "No release changes were made.",
                )
                return 0
            append_summary(
                args.summary,
                f"## Runtime release skipped\n\n"
                f"GNU Octave **{metadata['octave_version']}** became covered by published release "
                f"`{covered_tag}` while these builds were running. No tag or release was written.",
            )
            return 0
    if args.mode == "manual":
        ensure_tag(args.repository, tag, commit, metadata, token)
    elif tag_commit(args.repository, tag, token) != commit:
        raise ReleaseError(f"Tag {tag} does not point to the built commit {commit}")

    release, _, status = github_json(
        args.repository, f"releases/tags/{quote(tag, safe='')}", token=token
    )
    if status == 404:
        tag_match = PUSH_TAG_RE.fullmatch(tag)
        suffix = tag_match.group("suffix") if tag_match else None
        is_prerelease = bool(suffix and not suffix.isdigit())
        release, _, status = github_json(
            args.repository,
            "releases",
            token=token,
            method="POST",
            payload={
                "tag_name": tag,
                "target_commitish": commit,
                "name": f"Minimal GNU Octave runtime {tag}",
                "body": release_body(metadata, args.run_url, tag),
                "draft": True,
                "prerelease": is_prerelease,
            },
        )
        if status not in (200, 201) or not isinstance(release, dict):
            raise ReleaseError(f"Could not create a draft release for {tag}")

    release_id = release.get("id")
    if not isinstance(release_id, int):
        raise ReleaseError(f"GitHub returned an invalid release record for {tag}")
    existing_assets = {asset["name"]: asset for asset in release.get("assets", []) if isinstance(asset, dict)}
    expected_assets = {path.name: path for path in paths}
    for name, path in expected_assets.items():
        local_digest = file_sha256(path)
        existing = existing_assets.get(name)
        if existing:
            remote_digest = fetch_asset_digest(args.repository, existing, token)
            if remote_digest != local_digest:
                raise ReleaseError(f"Refusing to overwrite existing release asset with different bytes: {name}")
            continue
        subprocess.run(
            ["gh", "release", "upload", tag, str(path), "--repo", args.repository],
            check=True,
            env={**os.environ, "GH_TOKEN": token},
        )
        # Refresh the asset list after each upload so retries only ever add missing names.
        release, _, status = github_json(
            args.repository, f"releases/{release_id}", token=token
        )
        if status != 200 or not isinstance(release, dict):
            raise ReleaseError(f"Could not refresh draft release {tag}")
        existing_assets = {asset["name"]: asset for asset in release.get("assets", []) if isinstance(asset, dict)}
        uploaded = existing_assets.get(name)
        if not uploaded or fetch_asset_digest(args.repository, uploaded, token) != local_digest:
            raise ReleaseError(f"Uploaded release asset failed byte-for-byte verification: {name}")

    release, _, status = github_json(args.repository, f"releases/{release_id}", token=token)
    if status != 200 or not isinstance(release, dict):
        raise ReleaseError(f"Could not inspect final release asset set for {tag}")
    final_assets = {asset["name"]: asset for asset in release.get("assets", []) if isinstance(asset, dict)}
    if set(final_assets) != set(expected_assets):
        extras = sorted(set(final_assets) - set(expected_assets))
        missing = sorted(set(expected_assets) - set(final_assets))
        raise ReleaseError(f"Release asset set mismatch; missing={missing}, extra={extras}")
    for name, path in expected_assets.items():
        if fetch_asset_digest(args.repository, final_assets[name], token) != file_sha256(path):
            raise ReleaseError(f"Release asset digest changed during publication: {name}")

    if release.get("draft"):
        _, _, status = github_json(
            args.repository,
            f"releases/{release_id}",
            token=token,
            method="PATCH",
            payload={"draft": False},
        )
        if status not in (200, 201):
            raise ReleaseError(f"Could not publish draft release {tag}")
    url = str(release.get("html_url", f"https://github.com/{args.repository}/releases/tag/{tag}"))
    append_summary(
        args.summary,
        f"## Runtime release published\n\n- Release: [{tag}]({url})\n- GNU Octave: **{metadata['octave_version']}**\n- Build run: {args.run_url}\n- Verified assets: {len(expected_assets)}",
    )
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)
    resolve = subparsers.add_parser("resolve", help="download and verify the selected upstream archives")
    resolve.add_argument("--mode", choices=("manual", "tag"), required=True)
    resolve.add_argument("--publish", action="store_true")
    resolve.add_argument("--repository", required=True)
    resolve.add_argument("--tag", default="")
    resolve.add_argument("--version", default="")
    resolve.add_argument("--ref", default="")
    resolve.add_argument("--default-branch", default="main")
    resolve.add_argument("--workflow-sha", required=True)
    resolve.add_argument("--run-url", required=True)
    resolve.add_argument("--metadata", default="release-inputs.json")
    resolve.add_argument("--summary", default=os.environ.get("GITHUB_STEP_SUMMARY"))
    resolve.add_argument("--token", default=None)
    resolve.set_defaults(func=resolve_inputs)
    publish = subparsers.add_parser("publish", help="publish a verified runtime release")
    publish.add_argument("--mode", choices=("manual", "tag"), required=True)
    publish.add_argument("--repository", required=True)
    publish.add_argument("--tag", default="")
    publish.add_argument("--metadata", required=True)
    publish.add_argument("--assets-root", required=True)
    publish.add_argument("--run-url", required=True)
    publish.add_argument("--summary", default=os.environ.get("GITHUB_STEP_SUMMARY"))
    publish.add_argument("--token", default=None)
    publish.set_defaults(func=publish_release)
    return parser


def main() -> int:
    args = build_parser().parse_args()
    try:
        return int(args.func(args))
    except (ReleaseError, HTTPError, URLError, OSError, ValueError, KeyError, subprocess.CalledProcessError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
