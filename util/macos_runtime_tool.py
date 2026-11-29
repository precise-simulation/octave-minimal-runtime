#!/usr/bin/env python3
"""Prepare and verify the relocatable FEATool GNU Octave macOS arm64 runtime."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path


OCTAVE_VERSION = "11.3.0"
PROFILE = "headless-cli-featool"
ARTIFACT = "featool-octave-runtime-macos-arm64"
PLATFORM = "macos-arm64"
MANIFEST_NAME = "runtime-manifest.json"
DEPENDENCY_DIR = Path("lib/runtime-deps")
SYSTEM_PREFIXES = ("/usr/lib/", "/System/Library/")


class RuntimeErrorWithContext(RuntimeError):
    pass


@dataclass(frozen=True)
class DependencyEdge:
    image: Path
    load_command: str
    target: Path


def run(argv: list[str], *, env: dict[str, str] | None = None, check: bool = True) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(argv, text=True, capture_output=True, env=env)
    if check and result.returncode != 0:
        raise RuntimeErrorWithContext(
            f"command failed ({result.returncode}): {' '.join(argv)}\n{result.stdout}{result.stderr}"
        )
    return result


def require_commands(commands: list[str]) -> None:
    missing = [command for command in commands if shutil.which(command) is None]
    if missing:
        raise RuntimeErrorWithContext("required command(s) missing: " + ", ".join(sorted(missing)))


def path_is_within(path: Path, root: Path) -> bool:
    try:
        path.resolve().relative_to(root.resolve())
        return True
    except ValueError:
        return False


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def is_macho(path: Path) -> bool:
    if not path.is_file() or path.is_symlink():
        return False
    result = run(["file", "-b", str(path)], check=False)
    return result.returncode == 0 and "Mach-O" in result.stdout


def macho_files(root: Path) -> list[Path]:
    return [path for path in sorted(root.rglob("*"), key=lambda item: item.as_posix()) if is_macho(path)]


def dylib_id(path: Path) -> str | None:
    result = run(["otool", "-D", str(path)], check=False)
    if result.returncode != 0:
        return None
    lines = [line.strip() for line in result.stdout.splitlines()[1:] if line.strip()]
    return lines[0] if lines else None


def linked_libraries(path: Path) -> list[str]:
    result = run(["otool", "-L", str(path)])
    identifier = dylib_id(path)
    dependencies: list[str] = []
    for raw in result.stdout.splitlines()[1:]:
        value = raw.strip().split(" (", 1)[0]
        if value and value != identifier:
            dependencies.append(value)
    return dependencies


def rpaths(path: Path) -> list[str]:
    result = run(["otool", "-l", str(path)])
    lines = result.stdout.splitlines()
    values: list[str] = []
    for index, line in enumerate(lines):
        if line.strip() != "cmd LC_RPATH":
            continue
        for candidate in lines[index + 1 : index + 8]:
            stripped = candidate.strip()
            if stripped.startswith("path "):
                values.append(stripped[5:].split(" (offset ", 1)[0])
                break
    return values


def is_system_dependency(value: str) -> bool:
    return value.startswith(SYSTEM_PREFIXES)


def expand_loader_token(value: str, image: Path, executable_dir: Path) -> Path | None:
    if value == "@loader_path":
        return image.parent
    if value.startswith("@loader_path/"):
        return image.parent / value.removeprefix("@loader_path/")
    if value == "@executable_path":
        return executable_dir
    if value.startswith("@executable_path/"):
        return executable_dir / value.removeprefix("@executable_path/")
    if value.startswith("/"):
        return Path(value)
    return None


def map_configured_prefix(path: Path, configured_prefix: Path, root: Path) -> Path:
    try:
        relative = path.relative_to(configured_prefix)
    except ValueError:
        return path
    return root / relative


def resolve_dependency(
    value: str,
    *,
    source_image: Path,
    root: Path,
    configured_prefix: Path,
    executable_dir: Path,
) -> Path:
    if value.startswith("/"):
        candidate = map_configured_prefix(Path(value), configured_prefix, root)
        if candidate.exists():
            return candidate.resolve()
        raise RuntimeErrorWithContext(f"dependency does not exist for {source_image}: {value}")

    direct = expand_loader_token(value, source_image, executable_dir)
    if direct is not None:
        candidate = map_configured_prefix(direct, configured_prefix, root)
        if candidate.exists():
            return candidate.resolve()
        raise RuntimeErrorWithContext(
            f"dependency does not resolve for {source_image}: {value} -> {candidate}"
        )

    if value.startswith("@rpath/"):
        suffix = value.removeprefix("@rpath/")
        considered: list[str] = []
        matches: list[Path] = []
        for entry in rpaths(source_image):
            expanded = expand_loader_token(entry, source_image, executable_dir)
            if expanded is None:
                considered.append(entry)
                continue
            candidate = map_configured_prefix(expanded / suffix, configured_prefix, root)
            considered.append(str(candidate))
            if candidate.exists():
                resolved = candidate.resolve()
                if resolved not in matches:
                    matches.append(resolved)
        if len(matches) == 1:
            return matches[0]
        if len(matches) > 1:
            raise RuntimeErrorWithContext(
                f"ambiguous @rpath dependency for {source_image}: {value}; matches={matches}"
            )
        raise RuntimeErrorWithContext(
            f"@rpath dependency does not resolve for {source_image}: {value}; considered={considered}"
        )

    raise RuntimeErrorWithContext(f"unsupported Mach-O dependency form for {source_image}: {value}")


def copy_external_dependency(source: Path, dependency_root: Path) -> Path:
    real_source = source.resolve()
    destination = dependency_root / real_source.name
    if destination.exists():
        if sha256_file(destination) != sha256_file(real_source):
            raise RuntimeErrorWithContext(
                f"dependency basename collision for {destination.name}: {destination} vs {real_source}"
            )
        return destination.resolve()
    shutil.copy2(real_source, destination)
    return destination.resolve()


def stage_dependency_closure(
    root: Path, configured_prefix: Path
) -> tuple[list[DependencyEdge], list[dict[str, str]]]:
    dependency_root = root / DEPENDENCY_DIR
    dependency_root.mkdir(parents=True, exist_ok=True)
    executable_dir = root / "bin"
    queue: list[tuple[Path, Path]] = [(path, path) for path in macho_files(root)]
    processed_sources: set[Path] = set()
    source_to_staged: dict[Path, Path] = {source.resolve(): staged.resolve() for source, staged in queue}
    edges: list[DependencyEdge] = []
    provenance: dict[str, dict[str, str]] = {}

    while queue:
        source_image, staged_image = queue.pop(0)
        source_key = source_image.resolve()
        if source_key in processed_sources:
            continue
        processed_sources.add(source_key)
        for dependency in linked_libraries(source_image):
            if is_system_dependency(dependency):
                continue
            target_source = resolve_dependency(
                dependency,
                source_image=source_image,
                root=root,
                configured_prefix=configured_prefix,
                executable_dir=executable_dir,
            )
            target_key = target_source.resolve()
            if path_is_within(target_key, root):
                target_staged = target_key
            else:
                target_staged = source_to_staged.get(target_key)
                if target_staged is None:
                    target_staged = copy_external_dependency(target_key, dependency_root)
                    source_to_staged[target_key] = target_staged
                    queue.append((target_key, target_staged))
                    provenance[target_staged.name] = {
                        "path": (DEPENDENCY_DIR / target_staged.name).as_posix(),
                        "source_path": str(target_key),
                        "sha256": sha256_file(target_key),
                    }
            edges.append(DependencyEdge(staged_image.resolve(), dependency, target_staged.resolve()))

    return edges, [provenance[key] for key in sorted(provenance)]


def relative_loader_reference(image: Path, target: Path) -> str:
    relative = os.path.relpath(target, image.parent).replace(os.sep, "/")
    return "@loader_path/" + relative


def patch_dependency_closure(root: Path, edges: list[DependencyEdge]) -> None:
    seen: set[tuple[Path, str, Path]] = set()
    for edge in edges:
        key = (edge.image, edge.load_command, edge.target)
        if key in seen:
            continue
        seen.add(key)
        replacement = relative_loader_reference(edge.image, edge.target)
        if replacement != edge.load_command:
            run(["install_name_tool", "-change", edge.load_command, replacement, str(edge.image)])

    for image in macho_files(root):
        if dylib_id(image) is not None:
            run(["install_name_tool", "-id", "@loader_path/" + image.name, str(image)])
        for entry in rpaths(image):
            if not entry.startswith(SYSTEM_PREFIXES):
                run(["install_name_tool", "-delete_rpath", entry, str(image)])


def ad_hoc_sign(root: Path) -> None:
    for image in sorted(macho_files(root), key=lambda path: len(path.parts), reverse=True):
        run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(image)])


def verify_codesign(root: Path) -> None:
    failures: list[str] = []
    for image in macho_files(root):
        result = run(["codesign", "--verify", "--strict", "--verbose=2", str(image)], check=False)
        if result.returncode != 0:
            failures.append(f"{image.relative_to(root)}: {result.stdout.strip()} {result.stderr.strip()}")
    if failures:
        raise RuntimeErrorWithContext("code signature verification failed:\n" + "\n".join(failures[:40]))


def ensure_internal_symlinks(root: Path) -> None:
    failures: list[str] = []
    for path in sorted(root.rglob("*"), key=lambda item: item.as_posix()):
        if not path.is_symlink():
            continue
        try:
            target = path.resolve(strict=True)
        except OSError:
            failures.append(f"broken symlink: {path.relative_to(root)} -> {os.readlink(path)}")
            continue
        if not path_is_within(target, root):
            failures.append(f"external symlink: {path.relative_to(root)} -> {os.readlink(path)}")
    if failures:
        raise RuntimeErrorWithContext("\n".join(failures[:40]))


def audit_architecture(root: Path) -> None:
    failures: list[str] = []
    for image in macho_files(root):
        description = run(["file", "-b", str(image)]).stdout.strip()
        if "arm64" not in description or "x86_64" in description:
            failures.append(f"{image.relative_to(root)}: {description}")
    if failures:
        raise RuntimeErrorWithContext(
            "runtime contains non-arm64-only Mach-O files:\n" + "\n".join(failures[:40])
        )


def macho_minos(path: Path) -> str | None:
    result = run(["otool", "-l", str(path)])
    lines = result.stdout.splitlines()
    versions: list[tuple[tuple[int, ...], str]] = []
    current_command = ""
    for line in lines:
        stripped = line.strip()
        if stripped.startswith("cmd LC_"):
            current_command = stripped.removeprefix("cmd ")
            continue
        value = None
        if current_command == "LC_BUILD_VERSION" and stripped.startswith("minos "):
            value = stripped.split(None, 1)[1]
        elif current_command == "LC_VERSION_MIN_MACOSX" and stripped.startswith("version "):
            value = stripped.split(None, 1)[1]
        if value is not None:
            try:
                versions.append((tuple(int(part) for part in value.split(".")), value))
            except ValueError:
                pass
    return max(versions, key=lambda item: item[0])[1] if versions else None


def version_tuple(value: str) -> tuple[int, ...]:
    return tuple(int(part) for part in value.split("."))


def audit_deployment_target(root: Path, declared_target: str) -> dict[str, str]:
    observed: dict[str, str] = {}
    failures: list[str] = []
    declared = version_tuple(declared_target)
    for image in macho_files(root):
        minos = macho_minos(image)
        if minos is None:
            continue
        relative = image.relative_to(root).as_posix()
        observed[relative] = minos
        if version_tuple(minos) > declared:
            failures.append(f"{relative}: minos {minos} > declared {declared_target}")
    if failures:
        raise RuntimeErrorWithContext(
            "runtime exceeds declared macOS deployment target:\n" + "\n".join(failures[:40])
        )
    return observed


def audit_dependency_resolution(root: Path) -> None:
    failures: list[str] = []
    executable_dir = root / "bin"
    for image in macho_files(root):
        for dependency in linked_libraries(image):
            if is_system_dependency(dependency):
                continue
            try:
                target = resolve_dependency(
                    dependency,
                    source_image=image,
                    root=root,
                    configured_prefix=root,
                    executable_dir=executable_dir,
                )
            except RuntimeErrorWithContext as exc:
                failures.append(str(exc))
                continue
            if not path_is_within(target, root):
                failures.append(
                    f"{image.relative_to(root)} resolves externally: {dependency} -> {target}"
                )
    if failures:
        raise RuntimeErrorWithContext(
            "Mach-O dependency closure is not self-contained:\n" + "\n".join(failures[:40])
        )


def audit_loader_metadata(root: Path) -> None:
    failures: list[str] = []
    for image in macho_files(root):
        for dependency in linked_libraries(image):
            if dependency.startswith("/opt/homebrew/"):
                failures.append(f"{image.relative_to(root)} references Homebrew: {dependency}")
            elif not is_system_dependency(dependency) and not dependency.startswith("@loader_path/"):
                failures.append(
                    f"{image.relative_to(root)} has non-canonical dependency: {dependency}"
                )
        for entry in rpaths(image):
            if entry.startswith("/opt/homebrew/") or entry.startswith("/Users/runner/"):
                failures.append(f"{image.relative_to(root)} contains external rpath: {entry}")
    if failures:
        raise RuntimeErrorWithContext("external loader metadata remains:\n" + "\n".join(failures[:40]))


def scan_forbidden_prefixes(root: Path, prefixes: list[str]) -> None:
    cleaned = sorted({prefix for prefix in prefixes if prefix}, key=len, reverse=True)
    matches: list[str] = []
    for path in sorted(root.rglob("*"), key=lambda item: item.as_posix()):
        if not path.is_file() or path.is_symlink():
            continue
        try:
            data = path.read_bytes()
        except OSError:
            continue
        for prefix in cleaned:
            if prefix.encode() in data:
                matches.append(f"{path.relative_to(root)} contains forbidden prefix {prefix!r}")
                break
    if matches:
        raise RuntimeErrorWithContext(
            "runtime contains build/source path references:\n" + "\n".join(matches[:40])
        )


def manifest_entries(root: Path) -> list[dict[str, object]]:
    entries: list[dict[str, object]] = []
    for path in sorted(root.rglob("*"), key=lambda item: item.relative_to(root).as_posix()):
        relative = path.relative_to(root).as_posix()
        if relative == MANIFEST_NAME:
            continue
        info = path.lstat()
        mode = f"{stat.S_IMODE(info.st_mode):04o}"
        if stat.S_ISLNK(info.st_mode):
            entries.append({"path": relative, "type": "symlink", "mode": mode, "target": os.readlink(path)})
        elif stat.S_ISDIR(info.st_mode):
            entries.append({"path": relative, "type": "directory", "mode": mode})
        elif stat.S_ISREG(info.st_mode):
            entries.append(
                {
                    "path": relative,
                    "type": "file",
                    "mode": mode,
                    "bytes": info.st_size,
                    "sha256": sha256_file(path),
                }
            )
        else:
            raise RuntimeErrorWithContext(f"unsupported payload entry type: {relative}")
    return entries


def payload_totals(entries: list[dict[str, object]]) -> dict[str, int]:
    files = [entry for entry in entries if entry["type"] == "file"]
    symlinks = [entry for entry in entries if entry["type"] == "symlink"]
    directories = [entry for entry in entries if entry["type"] == "directory"]
    return {
        "payload_entries": len(entries),
        "payload_files": len(files),
        "payload_symlinks": len(symlinks),
        "payload_directories": len(directories),
        "payload_bytes": sum(int(entry["bytes"]) for entry in files),
    }


def first_line(argv: list[str]) -> str:
    result = run(argv, check=False)
    text = result.stdout.strip() or result.stderr.strip()
    return text.splitlines()[0] if text else ""


def build_provenance() -> dict[str, object]:
    provenance: dict[str, object] = {
        "machine": first_line(["uname", "-m"]),
        "macos": first_line(["sw_vers", "-productVersion"]),
        "xcode": first_line(["xcodebuild", "-version"]),
        "clang": first_line(["clang", "--version"]),
        "gfortran": first_line(["gfortran", "--version"]),
    }
    if shutil.which("brew") is not None:
        result = run(["brew", "list", "--versions"], check=False)
        if result.returncode == 0:
            provenance["homebrew_packages"] = sorted(
                line for line in result.stdout.splitlines() if line.strip()
            )
    return provenance


def read_configure_args(path: Path | None) -> list[str]:
    if path is None:
        return []
    return [line for line in path.read_text(encoding="utf-8").splitlines() if line]


def write_manifest(
    args: argparse.Namespace,
    dependency_provenance: list[dict[str, str]],
    minos: dict[str, str],
) -> dict[str, object]:
    root = args.runtime_root.resolve()
    entries = manifest_entries(root)
    manifest: dict[str, object] = {
        "format_version": 1,
        "artifact": ARTIFACT,
        "platform": PLATFORM,
        "profile": PROFILE,
        "octave_version": OCTAVE_VERSION,
        "source_archive": args.source_archive,
        "source_sha256": args.source_sha256.lower(),
        "configured_prefix": args.configured_prefix,
        "deployment_target": args.deployment_target,
        "signing": "adhoc",
        "runtime_dependency_provenance": dependency_provenance,
        "runtime_dependencies": [item["path"] for item in dependency_provenance],
        "macho_minos": minos,
        "configure_args": read_configure_args(args.configure_args_file),
        "build_provenance": build_provenance(),
        **payload_totals(entries),
        "files": entries,
    }
    (root / MANIFEST_NAME).write_text(
        json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    return manifest


def verify_manifest_identity(manifest: dict[str, object], expected_profile: str) -> None:
    expected = {
        "format_version": 1,
        "artifact": ARTIFACT,
        "platform": PLATFORM,
        "profile": expected_profile,
        "octave_version": OCTAVE_VERSION,
    }
    failures = [
        f"{key}: expected {value!r}, got {manifest.get(key)!r}"
        for key, value in expected.items()
        if manifest.get(key) != value
    ]
    if failures:
        raise RuntimeErrorWithContext("invalid runtime manifest identity: " + "; ".join(failures))


def run_smoke(root: Path) -> None:
    launcher = root / "bin/featool-octave"
    if not launcher.is_file():
        raise RuntimeErrorWithContext(f"runtime launcher is missing: {launcher}")
    qualification = root / "share/featool/qualification"
    with tempfile.TemporaryDirectory(prefix="featool-octave-macos-smoke-") as home:
        Path(home, ".octaverc").write_text(
            "error('ambient user startup file was loaded');\n", encoding="utf-8"
        )
        environment = {"HOME": home, "PATH": "/usr/bin:/bin", "LANG": "C", "LC_ALL": "C"}
        expression = (
            "assert(strcmp(OCTAVE_VERSION,'11.3.0'));"
            "A=sparse([4 -1;-1 4]);b=[1;2];x=A\\b;assert(norm(A*x-b)<1e-12);"
            "f=fft([1 2 3 4]);assert(numel(f)==4);"
            "assert(~isempty(jsonencode(struct('a',1))));"
            "disp('MACOS_RUNTIME_RELOCATION_SMOKE=pass')"
        )
        result = run([str(launcher), "--quiet", "--eval", expression], env=environment, check=False)
        combined = result.stdout + result.stderr
        if result.returncode != 0 or "MACOS_RUNTIME_RELOCATION_SMOKE=pass" not in combined:
            raise RuntimeErrorWithContext(f"relocation smoke failed ({result.returncode})\n{combined}")

        mex_expression = (
            f"addpath('{qualification.as_posix()}');"
            "y=octave_runtime_mex_probe(41);assert(y==42);"
            "disp('MACOS_RUNTIME_MEX_SMOKE=pass')"
        )
        result = run([str(launcher), "--quiet", "--eval", mex_expression], env=environment, check=False)
        combined = result.stdout + result.stderr
        if result.returncode != 0 or "MACOS_RUNTIME_MEX_SMOKE=pass" not in combined:
            raise RuntimeErrorWithContext(
                f"MEX relocation smoke failed ({result.returncode})\n{combined}"
            )


def verify_tree(root: Path, expected_profile: str, smoke: bool) -> dict[str, object]:
    root = root.resolve()
    manifest_path = root / MANIFEST_NAME
    if not manifest_path.is_file():
        raise RuntimeErrorWithContext(f"runtime manifest is missing: {manifest_path}")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    verify_manifest_identity(manifest, expected_profile)
    expected_entries = manifest.get("files")
    actual_entries = manifest_entries(root)
    if expected_entries != actual_entries:
        expected_by_path = {
            str(entry.get("path")): entry for entry in expected_entries if isinstance(entry, dict)
        }
        actual_by_path = {str(entry.get("path")): entry for entry in actual_entries}
        differences = [
            path
            for path in sorted(set(expected_by_path) | set(actual_by_path))
            if expected_by_path.get(path) != actual_by_path.get(path)
        ]
        raise RuntimeErrorWithContext(
            "runtime payload differs from manifest at: " + ", ".join(differences[:40])
        )
    for key, value in payload_totals(actual_entries).items():
        if manifest.get(key) != value:
            raise RuntimeErrorWithContext(
                f"manifest {key} mismatch: expected {manifest.get(key)!r}, found {value!r}"
            )
    ensure_internal_symlinks(root)
    audit_architecture(root)
    audit_loader_metadata(root)
    audit_dependency_resolution(root)
    deployment_target = str(manifest.get("deployment_target", ""))
    if not deployment_target:
        raise RuntimeErrorWithContext("manifest deployment_target is missing")
    actual_minos = audit_deployment_target(root, deployment_target)
    if manifest.get("macho_minos") != actual_minos:
        raise RuntimeErrorWithContext("Mach-O deployment-target evidence differs from manifest")
    verify_codesign(root)
    if smoke:
        run_smoke(root)
    return manifest


def verify_archive(archive: Path, expected_profile: str, smoke: bool) -> None:
    archive = archive.resolve()
    if not archive.is_file():
        raise RuntimeErrorWithContext(f"archive is missing: {archive}")
    tar_command = shutil.which("gtar") or shutil.which("tar")
    if tar_command is None:
        raise RuntimeErrorWithContext("tar command is missing")
    with tempfile.TemporaryDirectory(prefix="featool-octave-macos-archive-") as temp:
        root = Path(temp)
        run([tar_command, "--zstd", "-xf", str(archive), "-C", str(root)])
        verify_tree(root, expected_profile, smoke)


def prepare(args: argparse.Namespace) -> int:
    root = args.runtime_root.resolve()
    if not root.is_dir():
        raise RuntimeErrorWithContext(f"runtime root is missing: {root}")
    require_commands(["codesign", "file", "install_name_tool", "otool", "sw_vers", "xcodebuild"])
    edges, dependency_provenance = stage_dependency_closure(root, Path(args.configured_prefix))
    patch_dependency_closure(root, edges)
    ensure_internal_symlinks(root)
    audit_architecture(root)
    audit_loader_metadata(root)
    audit_dependency_resolution(root)
    minos = audit_deployment_target(root, args.deployment_target)
    scan_forbidden_prefixes(root, args.forbidden_prefix)
    ad_hoc_sign(root)
    verify_codesign(root)
    manifest = write_manifest(args, dependency_provenance, minos)
    print("runtime_prepare=pass")
    print(f"runtime_files={manifest['payload_files']}")
    print(f"runtime_bytes={manifest['payload_bytes']}")
    print(f"runtime_dependencies={len(dependency_provenance)}")
    print(f"deployment_target={args.deployment_target}")
    return 0


def verify(args: argparse.Namespace) -> int:
    require_commands(["codesign", "file", "otool"])
    manifest = verify_tree(args.runtime_root, args.expected_profile, args.smoke)
    print("runtime_tree=pass")
    print(f"runtime_profile={manifest['profile']}")
    print(f"runtime_files={manifest['payload_files']}")
    print(f"runtime_bytes={manifest['payload_bytes']}")
    if args.archive is not None:
        verify_archive(args.archive, args.expected_profile, args.smoke)
        print("runtime_archive=pass")
    print("verification=pass")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)
    prepare_parser = subparsers.add_parser(
        "prepare", help="stage Mach-O closure, relocate, sign, and write manifest"
    )
    prepare_parser.add_argument("--runtime-root", type=Path, required=True)
    prepare_parser.add_argument("--source-archive", required=True)
    prepare_parser.add_argument("--source-sha256", required=True)
    prepare_parser.add_argument("--configured-prefix", required=True)
    prepare_parser.add_argument("--deployment-target", required=True)
    prepare_parser.add_argument("--configure-args-file", type=Path)
    prepare_parser.add_argument("--forbidden-prefix", action="append", default=[])
    prepare_parser.set_defaults(func=prepare)
    verify_parser = subparsers.add_parser("verify", help="verify runtime tree and optional archive")
    verify_parser.add_argument("--runtime-root", type=Path, required=True)
    verify_parser.add_argument("--expected-profile", default=PROFILE)
    verify_parser.add_argument("--archive", type=Path)
    verify_parser.add_argument("--smoke", action="store_true")
    verify_parser.set_defaults(func=verify)
    return parser


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()
    try:
        return int(args.func(args))
    except RuntimeErrorWithContext as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
