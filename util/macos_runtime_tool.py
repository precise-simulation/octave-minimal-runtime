#!/usr/bin/env python3
"""Prepare and verify the relocatable standalone GNU Octave macOS runtime."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path


OCTAVE_VERSION = "11.3.0"
PROFILE = "headless-cli-minimal"
RUNNER_PROFILE = "headless-cli-runner"
QT_PROFILE = "qt-graphics"
ARCHITECTURE = os.environ.get("MACOS_RUNTIME_ARCHITECTURE", platform.machine()).lower()
if ARCHITECTURE == "amd64":
    ARCHITECTURE = "x86_64"
if ARCHITECTURE not in {"arm64", "x86_64"}:
    raise RuntimeError(f"unsupported macOS runtime architecture: {ARCHITECTURE}")
ARTIFACT = f"octave-minimal-runtime-macos-{ARCHITECTURE}"
PLATFORM = f"macos-{ARCHITECTURE}"
MANIFEST_NAME = "runtime-manifest.json"
DEPENDENCY_DIR = Path("lib/runtime-deps")
OCTAVE_LIBRARY_DIR = Path("lib/octave") / OCTAVE_VERSION
OCTAVE_EXECUTABLE_RPATH = f"@executable_path/../{OCTAVE_LIBRARY_DIR.as_posix()}"
SYSTEM_PREFIXES = ("/usr/lib/", "/System/Library/")
HOMEBREW_PREFIXES = ("/opt/homebrew/", "/usr/local/")
HOMEBREW_BUILD_FORMULAE = (
    "fast_float",
    "fftw",
    "gcc",
    "gnu-sed",
    "gnu-tar",
    "hdf5",
    "libtool",
    "openblas",
    "pcre2",
    "qhull",
    "rapidjson",
    "readline",
    "suite-sparse",
    "zstd",
)
OCTAVE_FORTRAN_DIAGNOSTIC_SUFFIXES = (
    "/liboctave/external/ranlib/advnst.f",
    "/liboctave/external/ranlib/genbet.f",
    "/liboctave/external/ranlib/genchi.f",
    "/liboctave/external/ranlib/genexp.f",
    "/liboctave/external/ranlib/genf.f",
    "/liboctave/external/ranlib/gengam.f",
    "/liboctave/external/ranlib/gennch.f",
    "/liboctave/external/ranlib/gennf.f",
    "/liboctave/external/ranlib/gennor.f",
    "/liboctave/external/ranlib/genunf.f",
    "/liboctave/external/ranlib/getcgn.f",
    "/liboctave/external/ranlib/getsd.f",
    "/liboctave/external/ranlib/ignpoi.f",
    "/liboctave/external/ranlib/ignuin.f",
    "/liboctave/external/ranlib/initgn.f",
    "/liboctave/external/ranlib/mltmod.f",
    "/liboctave/external/ranlib/setant.f",
    "/liboctave/external/ranlib/setgmn.f",
    "/liboctave/external/ranlib/setsd.f",
    "/liboctave/external/dassl/ddassl.f",
    "/liboctave/external/slatec-err/xermsg.f",
    "/liboctave/external/slatec-err/xerprn.f",
    "/liboctave/external/slatec-err/xerrwd.f",
    "/liboctave/external/slatec-err/xerrwv.f",
    "/liboctave/external/slatec-err/xersve.f",
    "/liboctave/external/slatec-err/xsetf.f",
    "/liboctave/external/slatec-err/xsetua.f",
    "/liboctave/util/d1mach.f",
    "/liboctave/util/i1mach.f",
    "/liboctave/util/r1mach.f",
)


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


def stable_provenance_path(path: Path, prefixes: list[Path]) -> str:
    resolved = path.resolve()
    for index, prefix in enumerate(prefixes):
        resolved_prefix = prefix.resolve()
        try:
            relative = resolved.relative_to(resolved_prefix)
        except ValueError:
            continue
        return f"<private-dependency-prefix-{index}>/{relative.as_posix()}"
    return str(resolved)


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


def is_load_root(path: Path) -> bool:
    if path.suffix in {".oct", ".mex"}:
        return True
    description = run(["file", "-b", str(path)]).stdout
    return "executable" in description and dylib_id(path) is None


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


def expanded_rpaths(
    image: Path,
    *,
    root: Path,
    configured_prefix: Path,
    executable_dir: Path,
) -> list[Path]:
    expanded_values: list[Path] = []
    for entry in rpaths(image):
        expanded = expand_loader_token(entry, image, executable_dir)
        if expanded is None:
            continue
        mapped = map_configured_prefix(expanded, configured_prefix, root)
        resolved = mapped.resolve() if mapped.exists() else mapped
        if resolved not in expanded_values:
            expanded_values.append(resolved)
    return expanded_values


def merge_runpath_stack(*groups: list[Path] | tuple[Path, ...]) -> tuple[Path, ...]:
    merged: list[Path] = []
    for group in groups:
        for path in group:
            if path not in merged:
                merged.append(path)
    return tuple(merged)


def resolve_dependency(
    value: str,
    *,
    source_image: Path,
    root: Path,
    configured_prefix: Path,
    executable_dir: Path,
    inherited_rpaths: tuple[Path, ...] = (),
    fallback_rpaths: tuple[Path, ...] = (),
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
        search_dirs = merge_runpath_stack(
            expanded_rpaths(
                source_image,
                root=root,
                configured_prefix=configured_prefix,
                executable_dir=executable_dir,
            ),
            inherited_rpaths,
            fallback_rpaths,
        )
        for directory in search_dirs:
            candidate = map_configured_prefix(directory / suffix, configured_prefix, root)
            considered.append(str(candidate))
            if candidate.exists():
                return candidate.resolve()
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
    destination.chmod(destination.stat().st_mode | stat.S_IWUSR)
    return destination.resolve()


def stage_dependency_closure(
    root: Path,
    configured_prefix: Path,
    qt_platform_plugin: Path | None = None,
    private_dependency_prefixes: list[Path] | None = None,
) -> tuple[list[DependencyEdge], list[dict[str, str]]]:
    private_dependency_prefixes = [
        path.resolve() for path in (private_dependency_prefixes or [])
    ]
    private_dependency_library_dirs = tuple(
        directory.resolve()
        for prefix in private_dependency_prefixes
        for directory in (prefix / "lib", prefix / "lib64")
        if directory.is_dir()
    )
    dependency_root = root / DEPENDENCY_DIR
    dependency_root.mkdir(parents=True, exist_ok=True)
    executable_dir = root / "bin"
    octave_cli = (root / "bin/octave-cli").resolve()
    base_runpaths: tuple[Path, ...] = ()
    if octave_cli.is_file() and is_macho(octave_cli):
        base_runpaths = tuple(
            expanded_rpaths(
                octave_cli,
                root=root,
                configured_prefix=configured_prefix,
                executable_dir=executable_dir,
            )
        )

    all_root_machos = macho_files(root)
    queue: list[tuple[Path, Path, tuple[Path, ...]]] = []
    for path in all_root_machos:
        if not is_load_root(path):
            continue
        inherited = base_runpaths if path.suffix in {".oct", ".mex"} else ()
        queue.append((path, path, inherited))

    processed_contexts: set[tuple[Path, tuple[Path, ...]]] = set()
    source_to_staged: dict[Path, Path] = {
        path.resolve(): path.resolve() for path in all_root_machos
    }
    edges: list[DependencyEdge] = []
    provenance: dict[str, dict[str, str]] = {}
    if qt_platform_plugin is not None:
        gui = next((path for path in all_root_machos if path.name == "octave-gui"), None)
        if gui is None or not qt_platform_plugin.is_file():
            raise RuntimeErrorWithContext("Qt profile requires octave-gui and the Cocoa platform plugin")
        plugin = qt_platform_plugin.resolve()
        plugin_root = root / "lib/qt/plugins"
        platform_dir = plugin_root / "platforms"
        platform_dir.mkdir(parents=True, exist_ok=True)
        staged_plugin = copy_external_dependency(plugin, platform_dir)
        (gui.parent / "qt.conf").write_text(
            f"[Paths]\nPlugins = {os.path.relpath(plugin_root, gui.parent)}\n", encoding="ascii"
        )
        source_to_staged[plugin] = staged_plugin
        queue.append((plugin, staged_plugin, ()))
        provenance[staged_plugin.name] = {
            "path": staged_plugin.relative_to(root).as_posix(),
            "source_path": str(plugin),
            "sha256": sha256_file(plugin),
        }

    while queue:
        source_image, staged_image, inherited_rpaths = queue.pop(0)
        source_key = source_image.resolve()
        context_key = (source_key, inherited_rpaths)
        if context_key in processed_contexts:
            continue
        processed_contexts.add(context_key)
        local_rpaths = expanded_rpaths(
            source_image,
            root=root,
            configured_prefix=configured_prefix,
            executable_dir=executable_dir,
        )
        next_rpaths = merge_runpath_stack(local_rpaths, inherited_rpaths)
        for dependency in linked_libraries(source_image):
            if is_system_dependency(dependency):
                continue
            target_source = resolve_dependency(
                dependency,
                source_image=source_image,
                root=root,
                configured_prefix=configured_prefix,
                executable_dir=executable_dir,
                inherited_rpaths=inherited_rpaths,
                fallback_rpaths=private_dependency_library_dirs,
            )
            target_key = target_source.resolve()
            if path_is_within(target_key, root):
                target_staged = target_key
            else:
                target_staged = source_to_staged.get(target_key)
                if target_staged is None:
                    target_staged = copy_external_dependency(target_key, dependency_root)
                    source_to_staged[target_key] = target_staged
                    provenance[target_staged.name] = {
                        "path": (DEPENDENCY_DIR / target_staged.name).as_posix(),
                        "source_path": stable_provenance_path(
                            target_key, private_dependency_prefixes
                        ),
                        "sha256": sha256_file(target_key),
                    }
            if is_macho(target_key):
                queue.append((target_key, target_staged, next_rpaths))
            edges.append(DependencyEdge(staged_image.resolve(), dependency, target_staged.resolve()))

    edge_targets: dict[tuple[Path, str], Path] = {}
    for edge in edges:
        key = (edge.image, edge.load_command)
        previous = edge_targets.get(key)
        if previous is not None and previous != edge.target:
            raise RuntimeErrorWithContext(
                f"dependency resolves differently across loader contexts: "
                f"{edge.image} {edge.load_command}: {previous} vs {edge.target}"
            )
        edge_targets[key] = edge.target

    return edges, [provenance[key] for key in sorted(provenance)]


def relative_loader_reference(image: Path, target: Path) -> str:
    relative = os.path.relpath(target, image.parent).replace(os.sep, "/")
    return "@loader_path/" + relative


def octave_module_rpath(image: Path, root: Path) -> str | None:
    if image.resolve() == (root / "bin/octave-cli").resolve():
        return OCTAVE_EXECUTABLE_RPATH
    if image.name == "octave-gui":
        return relative_loader_reference(image, root / OCTAVE_LIBRARY_DIR)
    return None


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

    octave_library_root = (root / OCTAVE_LIBRARY_DIR).resolve()
    for image in macho_files(root):
        if dylib_id(image) is not None:
            if image.parent.resolve() == octave_library_root:
                identifier = "@rpath/" + image.name
            else:
                identifier = "@loader_path/" + image.name
            run(["install_name_tool", "-id", identifier, str(image)])
        for entry in rpaths(image):
            run(["install_name_tool", "-delete_rpath", entry, str(image)])
        module_rpath = octave_module_rpath(image, root)
        if module_rpath is not None:
            run(["install_name_tool", "-add_rpath", module_rpath, str(image)])


def strip_runtime_machos(root: Path) -> tuple[int, int]:
    stripped_files = 0
    stripped_bytes = 0
    for image in macho_files(root):
        before = image.stat().st_size
        run(["strip", "-x", str(image)])
        after = image.stat().st_size
        stripped_files += 1
        stripped_bytes += before - after
    return stripped_files, stripped_bytes


def ad_hoc_sign(root: Path) -> None:
    for image in sorted(macho_files(root), key=lambda path: len(path.parts), reverse=True):
        run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(image)])


def verify_codesign(root: Path, expected_signing: str = "adhoc") -> None:
    failures: list[str] = []
    for image in macho_files(root):
        result = run(["codesign", "--verify", "--strict", "--verbose=2", str(image)], check=False)
        if result.returncode != 0:
            failures.append(f"{image.relative_to(root)}: {result.stdout.strip()} {result.stderr.strip()}")
            continue
        details = run(["codesign", "--display", "--verbose=4", str(image)], check=False)
        combined = details.stdout + details.stderr
        if details.returncode != 0:
            failures.append(
                f"{image.relative_to(root)}: could not inspect code signature: {combined.strip()}"
            )
        elif expected_signing == "adhoc" and "Signature=adhoc" not in combined:
            failures.append(
                f"{image.relative_to(root)}: expected ad-hoc signature, got: {combined.strip()}"
            )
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
    other_architecture = "x86_64" if ARCHITECTURE == "arm64" else "arm64"
    for image in macho_files(root):
        description = run(["file", "-b", str(image)]).stdout.strip()
        if ARCHITECTURE not in description or other_architecture in description:
            failures.append(f"{image.relative_to(root)}: {description}")
    if failures:
        raise RuntimeErrorWithContext(
            f"runtime contains non-{ARCHITECTURE}-only Mach-O files:\n" + "\n".join(failures[:40])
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
    octave_library_root = (root / OCTAVE_LIBRARY_DIR).resolve()
    for image in macho_files(root):
        identifier = dylib_id(image)
        if identifier is not None:
            expected_identifier = (
                "@rpath/" + image.name
                if image.parent.resolve() == octave_library_root
                else "@loader_path/" + image.name
            )
            if identifier != expected_identifier:
                failures.append(
                    f"{image.relative_to(root)} has non-canonical install ID: "
                    f"{identifier}; expected {expected_identifier}"
                )
        for dependency in linked_libraries(image):
            if dependency.startswith(HOMEBREW_PREFIXES):
                failures.append(f"{image.relative_to(root)} references Homebrew: {dependency}")
            elif not is_system_dependency(dependency) and not dependency.startswith("@loader_path/"):
                failures.append(
                    f"{image.relative_to(root)} has non-canonical dependency: {dependency}"
                )
        entries = rpaths(image)
        module_rpath = octave_module_rpath(image, root)
        expected_rpaths = [module_rpath] if module_rpath is not None else []
        if entries != expected_rpaths:
            failures.append(
                f"{image.relative_to(root)} has unexpected rpaths: {entries}; "
                f"expected {expected_rpaths}"
            )
    if failures:
        raise RuntimeErrorWithContext("external loader metadata remains:\n" + "\n".join(failures[:40]))


def strip_allowed_octave_fortran_diagnostics(
    path: Path, data: bytes, source_prefix: str | None
) -> bytes:
    if source_prefix is None or not path.name.startswith("liboctave.") or path.suffix != ".dylib":
        return data
    sanitized = data
    prefix = source_prefix.encode()
    for suffix in OCTAVE_FORTRAN_DIAGNOSTIC_SUFFIXES:
        marker = prefix + suffix.encode() + b"\0"
        sanitized = sanitized.replace(marker, b"\0" * len(marker))
    return sanitized


def forbidden_prefix_context(data: bytes, prefix: str) -> str:
    needle = prefix.encode()
    offset = data.find(needle)
    if offset < 0:
        return ""
    lower = max(0, offset - 192)
    upper = min(len(data), offset + len(needle) + 384)
    nul_before = data.rfind(b"\0", lower, offset)
    if nul_before >= 0:
        lower = nul_before + 1
    nul_after = data.find(b"\0", offset + len(needle), upper)
    if nul_after >= 0:
        upper = nul_after
    raw = data[lower:upper]
    rendered = "".join(
        chr(byte) if 32 <= byte <= 126 else f"\\x{byte:02x}"
        for byte in raw
    )
    return rendered[:477] + "..." if len(rendered) > 480 else rendered


def scan_forbidden_prefixes(
    root: Path, prefixes: list[str], *, octave_source_prefix: str | None = None
) -> None:
    cleaned = sorted({prefix for prefix in prefixes if prefix}, key=len, reverse=True)
    matches: list[str] = []
    for path in sorted(root.rglob("*"), key=lambda item: item.as_posix()):
        if not path.is_file() or path.is_symlink():
            continue
        try:
            data = path.read_bytes()
        except OSError:
            continue
        if is_macho(path):
            data = strip_allowed_octave_fortran_diagnostics(
                path, data, octave_source_prefix
            )
        for prefix in cleaned:
            if prefix.encode() in data:
                context = forbidden_prefix_context(data, prefix)
                matches.append(
                    f"{path.relative_to(root)} contains forbidden prefix "
                    f"{prefix!r}: {context!r}"
                )
                break
    if matches:
        raise RuntimeErrorWithContext(
            "runtime contains build/source path references:\n" + "\n".join(matches[:40])
        )


def sanitize_fixed_length_prefix(root: Path, source_text: str, replacement_text: str) -> int:
    source = source_text.encode()
    replacement = replacement_text.encode()
    if len(source) != len(replacement):
        raise RuntimeErrorWithContext(
            "prefix replacement length mismatch: "
            f"{source_text!r} is {len(source)} bytes, stable placeholder is "
            f"{len(replacement)} bytes"
        )

    rewritten = 0
    for path in sorted(root.rglob("*"), key=lambda item: item.as_posix()):
        if not path.is_file() or path.is_symlink():
            continue
        try:
            data = path.read_bytes()
        except OSError:
            continue
        if source not in data:
            continue
        path.write_bytes(data.replace(source, replacement))
        rewritten += 1
    return rewritten


def sanitize_configured_prefix(root: Path, configured_prefix: str) -> int:
    return sanitize_fixed_length_prefix(
        root,
        configured_prefix,
        "/opt/octave-minimal-runtime",
    )


def private_dependency_placeholder(index: int, prefix: Path) -> str:
    source = str(prefix.resolve())
    base = f"/opt/octave-minimal-runtime/dep-{index}"
    source_bytes = source.encode()
    base_bytes = base.encode()
    if len(base_bytes) > len(source_bytes):
        raise RuntimeErrorWithContext(
            f"private dependency prefix is too short for stable placeholder: {source!r}"
        )
    return base + "_" * (len(source_bytes) - len(base_bytes))


def sanitize_private_dependency_prefixes(root: Path, prefixes: list[Path]) -> int:
    rewritten = 0
    for index, prefix in enumerate(prefixes):
        source = str(prefix.resolve())
        replacement = private_dependency_placeholder(index, prefix)
        rewritten += sanitize_fixed_length_prefix(root, source, replacement)
    return rewritten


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


def read_key_value_file(path: Path) -> dict[str, str]:
    if not path.is_file():
        raise RuntimeErrorWithContext(f"provenance file is missing: {path}")
    values: dict[str, str] = {}
    for line_number, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        key, separator, value = line.partition("=")
        if not separator or not key:
            raise RuntimeErrorWithContext(
                f"invalid provenance entry at {path}:{line_number}: {raw!r}"
            )
        if key in values:
            raise RuntimeErrorWithContext(f"duplicate provenance key in {path}: {key}")
        values[key] = value
    if not values:
        raise RuntimeErrorWithContext(f"provenance file is empty: {path}")
    return values


def build_provenance(
    profile: str,
    arpack_provenance_file: Path,
    openblas_provenance_file: Path | None = None,
) -> dict[str, object]:
    provenance: dict[str, object] = {
        "machine": first_line(["uname", "-m"]),
        "macos": first_line(["sw_vers", "-productVersion"]),
        "xcode": first_line(["xcodebuild", "-version"]),
        "sdk": first_line(["xcrun", "--sdk", "macosx", "--show-sdk-version"]),
        "clang": first_line(["clang", "--version"]),
        "gfortran": first_line(["gfortran", "--version"]),
        "runner_os": os.environ.get("RUNNER_OS", ""),
        "runner_arch": os.environ.get("RUNNER_ARCH", ""),
        "runner_image_os": os.environ.get("ImageOS", ""),
        "runner_image_version": os.environ.get("ImageVersion", ""),
        "arpack": read_key_value_file(arpack_provenance_file),
    }
    if openblas_provenance_file is not None:
        provenance["openblas"] = read_key_value_file(openblas_provenance_file)
    if shutil.which("brew") is not None:
        provenance["homebrew"] = first_line(["brew", "--version"])
        formulae = list(HOMEBREW_BUILD_FORMULAE)
        if openblas_provenance_file is not None:
            formulae.remove("openblas")
        if profile == QT_PROFILE:
            formulae.extend(("qtbase", "qttools", "qt5compat", "qscintilla2"))
        packages: list[str] = []
        for formula in formulae:
            result = run(["brew", "list", "--versions", formula], check=False)
            if result.returncode == 0:
                packages.extend(line for line in result.stdout.splitlines() if line.strip())
        provenance["homebrew_packages"] = sorted(packages)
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
    observed_max_minos = max(minos.values(), key=version_tuple) if minos else None
    manifest: dict[str, object] = {
        "format_version": 1,
        "artifact": ARTIFACT,
        "platform": PLATFORM,
        "architecture": ARCHITECTURE,
        "profile": args.profile,
        "octave_version": OCTAVE_VERSION,
        "source_url": args.source_url,
        "source_archive": args.source_archive,
        "source_sha256": args.source_sha256.lower(),
        "configured_prefix": args.configured_prefix,
        "deployment_target": args.deployment_target,
        "signing": "adhoc",
        "runtime_dependency_provenance": dependency_provenance,
        "runtime_dependencies": [item["path"] for item in dependency_provenance],
        "bundled_dylibs": [item["path"] for item in dependency_provenance],
        "macho_minos": minos,
        "observed_max_macos_minos": observed_max_minos,
        "runtime_layout": {
            "launcher": "bin/octave-runtime",
            "octave_cli": "bin/octave-cli",
            "mkoctfile": "bin/mkoctfile",
            "octave_config": "bin/octave-config",
            "dependency_dir": DEPENDENCY_DIR.as_posix(),
            "qualification_dir": "share/octave-minimal-runtime/qualification",
        },
        "configure_args": read_configure_args(args.configure_args_file),
        "build_provenance": build_provenance(
            args.profile,
            args.arpack_provenance_file,
            args.openblas_provenance_file,
        ),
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
        "architecture": ARCHITECTURE,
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


def verify_runner_layout(root: Path, manifest: dict[str, object]) -> None:
    forbidden = (
        root / "include",
        root / f"share/octave/{OCTAVE_VERSION}/etc/doc-cache",
        root / f"share/octave/{OCTAVE_VERSION}/etc/built-in-docstrings",
        root / "bin/mkoctfile",
        root / f"bin/mkoctfile-{OCTAVE_VERSION}",
        root / "bin/octave-config",
        root / f"bin/octave-config-{OCTAVE_VERSION}",
        root / "libexec/octave-minimal-runtime",
        root / "share/octave-minimal-runtime/qualification/octave_runtime_mex_probe.c",
        root / "share/octave-minimal-runtime/qualification/octave_runtime_oct_probe.cc",
    )
    present = [path.relative_to(root).as_posix() for path in forbidden if path.exists() or path.is_symlink()]
    if present:
        raise RuntimeErrorWithContext("runner payload retained SDK/build surfaces: " + ", ".join(present))
    packaged_mex = root / "share/octave-minimal-runtime/qualification/octave_runtime_mex_probe.mex"
    if not packaged_mex.is_file():
        raise RuntimeErrorWithContext(f"runner packaged MEX probe is missing: {packaged_mex}")
    if manifest.get("runner_parent_profile") != PROFILE:
        raise RuntimeErrorWithContext(
            f"runner parent profile mismatch: {manifest.get('runner_parent_profile')!r}"
        )
    runtime_layout = manifest.get("runtime_layout")
    if not isinstance(runtime_layout, dict):
        raise RuntimeErrorWithContext("runner runtime_layout is missing")
    if "mkoctfile" in runtime_layout or "octave_config" in runtime_layout:
        raise RuntimeErrorWithContext("runner runtime_layout still advertises SDK tools")


def run_smoke(root: Path, expected_profile: str) -> None:
    launcher = root / "bin/octave-runtime"
    if not launcher.is_file():
        raise RuntimeErrorWithContext(f"runtime launcher is missing: {launcher}")
    qualification = root / "share/octave-minimal-runtime/qualification"
    packaged_mex = qualification / "octave_runtime_mex_probe.mex"
    if not packaged_mex.is_file():
        raise RuntimeErrorWithContext(f"packaged MEX probe is missing: {packaged_mex}")
    runner_mode = expected_profile == RUNNER_PROFILE
    mkoctfile = root / "bin/mkoctfile"
    if not runner_mode and not mkoctfile.is_file():
        raise RuntimeErrorWithContext(f"packaged mkoctfile is missing: {mkoctfile}")
    octave_config = root / "bin/octave-config"
    if not runner_mode and not octave_config.is_file():
        raise RuntimeErrorWithContext(f"packaged octave-config is missing: {octave_config}")
    mex_source = qualification / "octave_runtime_mex_probe.c"
    if not runner_mode and not mex_source.is_file():
        raise RuntimeErrorWithContext(f"packaged MEX probe source is missing: {mex_source}")
    oct_source = qualification / "octave_runtime_oct_probe.cc"
    if not runner_mode and not oct_source.is_file():
        raise RuntimeErrorWithContext(f"packaged .oct probe source is missing: {oct_source}")
    with tempfile.TemporaryDirectory(prefix="octave-runtime-macos-smoke-") as temp:
        temp_root = Path(temp)
        home = temp_root / "home"
        home.mkdir()
        Path(home, ".octaverc").write_text(
            "error('ambient user startup file was loaded');\n", encoding="utf-8"
        )
        environment = {"HOME": str(home), "PATH": "/usr/bin:/bin", "LANG": "C", "LC_ALL": "C"}
        expression = (
            f"assert(strcmp(OCTAVE_VERSION,'{OCTAVE_VERSION}'));"
            "A=sparse([4 -1;-1 4]);b=[1;2];x=A\\b;assert(norm(A*x-b)<1e-12);"
            "e=eigs(sparse(diag(1:5)),1);assert(abs(e-5)<1e-8);"
            "f=fft([1 2 3 4]);assert(numel(f)==4);"
            "p=[0 0;1 0;0 1;1 1];"
            "k=convhull(p(:,1),p(:,2));assert(numel(k)>=4);"
            "t=delaunay(p(:,1),p(:,2));assert(rows(t)>=2);"
            "fn=[tempname() '.h5'];q=magic(3);save('-hdf5',fn,'q');"
            "clear q;load(fn);assert(isequal(q,magic(3)));unlink(fn);"
            "assert(~isempty(jsonencode(struct('a',1))));"
            "disp('MACOS_RUNTIME_RELOCATION_SMOKE=pass')"
        )
        result = run([str(launcher), "--quiet", "--eval", expression], env=environment, check=False)
        combined = result.stdout + result.stderr
        if result.returncode != 0 or "MACOS_RUNTIME_RELOCATION_SMOKE=pass" not in combined:
            raise RuntimeErrorWithContext(f"relocation smoke failed ({result.returncode})\n{combined}")

        if runner_mode:
            mex_expression = (
                f"addpath('{qualification.as_posix()}');"
                "y=octave_runtime_mex_probe(41);assert(y==42);"
                "disp('MACOS_RUNNER_PACKAGED_MEX=pass')"
            )
            result = run(
                [str(launcher), "--quiet", "--eval", mex_expression],
                env=environment,
                check=False,
            )
            combined = result.stdout + result.stderr
            if result.returncode != 0 or "MACOS_RUNNER_PACKAGED_MEX=pass" not in combined:
                raise RuntimeErrorWithContext(
                    f"runner packaged MEX smoke failed ({result.returncode})\n{combined}"
                )
            return

        built_mex = temp_root / "octave_runtime_mex_probe.mex"
        compile_environment = dict(environment)
        compile_environment["PATH"] = f"{root / 'bin'}:/usr/bin:/bin"
        configuration_variables = (
            "CPPFLAGS",
            "CXXFLAGS",
            "LDFLAGS",
            "F77",
            "FLIBS",
            "BLAS_LIBS",
            "LAPACK_LIBS",
            "FFTW3_LDFLAGS",
            "FFTW3F_LDFLAGS",
            "OCT_LINK_OPTS",
            "OCT_LINK_DEPS",
            "OCTAVE_LINK_OPTS",
        )
        for variable in configuration_variables:
            result = run([str(mkoctfile), "-p", variable], env=compile_environment)
            value = result.stdout.strip()
            if any(prefix.rstrip("/") in value for prefix in HOMEBREW_PREFIXES):
                raise RuntimeErrorWithContext(
                    f"packaged mkoctfile {variable} leaks Homebrew path: {value}"
                )
        expected_configuration = {
            "CC": "/usr/bin/clang",
            "CXX": "/usr/bin/clang++",
            "CXXLD": "/usr/bin/clang++",
            "OCTAVE_HOME": str(root),
            "OCTAVE_EXEC_HOME": str(root),
        }
        for variable, expected_value in expected_configuration.items():
            result = run([str(mkoctfile), "-p", variable], env=compile_environment)
            value = result.stdout.strip()
            if value != expected_value:
                raise RuntimeErrorWithContext(
                    f"packaged mkoctfile {variable} mismatch: expected {expected_value!r}, got {value!r}"
                )
        cxxflags = run([str(mkoctfile), "-p", "CXXFLAGS"], env=compile_environment).stdout.strip()
        if "-std=gnu++17" not in cxxflags:
            raise RuntimeErrorWithContext(
                f"packaged mkoctfile CXXFLAGS do not require C++17: {cxxflags}"
            )
        octave_config_expected = {
            "OCTINCLUDEDIR": str(root / f"include/octave-{OCTAVE_VERSION}/octave"),
            "OCTLIBDIR": str(root / f"lib/octave/{OCTAVE_VERSION}"),
        }
        for variable, expected_value in octave_config_expected.items():
            result = run([str(octave_config), "-p", variable], env=compile_environment)
            value = result.stdout.strip()
            if value != expected_value:
                raise RuntimeErrorWithContext(
                    f"packaged octave-config {variable} mismatch: "
                    f"expected {expected_value!r}, got {value!r}"
                )
        result = run(
            [str(mkoctfile), "--mex", str(mex_source), "-o", str(built_mex)],
            env=compile_environment,
            check=False,
        )
        combined = result.stdout + result.stderr
        if result.returncode != 0 or not built_mex.is_file():
            raise RuntimeErrorWithContext(
                f"packaged mkoctfile MEX build failed ({result.returncode})\n{combined}"
            )
        description = run(["file", "-b", str(built_mex)]).stdout.strip()
        other_architecture = "x86_64" if ARCHITECTURE == "arm64" else "arm64"
        if "Mach-O" not in description or ARCHITECTURE not in description or other_architecture in description:
            raise RuntimeErrorWithContext(f"packaged mkoctfile produced unexpected MEX: {description}")
        bad_dependencies = [
            dependency
            for dependency in linked_libraries(built_mex)
            if dependency.startswith(HOMEBREW_PREFIXES)
            or dependency.startswith("/private/tmp/")
            or dependency.startswith("/Users/runner/")
        ]
        if bad_dependencies:
            raise RuntimeErrorWithContext(
                "packaged mkoctfile produced MEX with external load paths: "
                + ", ".join(bad_dependencies)
            )
        bad_rpaths = [
            entry
            for entry in rpaths(built_mex)
            if entry.startswith(HOMEBREW_PREFIXES)
            or entry.startswith("/private/tmp/")
            or entry.startswith("/Users/runner/")
        ]
        if bad_rpaths:
            raise RuntimeErrorWithContext(
                "packaged mkoctfile produced MEX with external rpaths: "
                + ", ".join(bad_rpaths)
            )

        built_oct = temp_root / "octave_runtime_oct_probe.oct"
        result = run(
            [str(mkoctfile), str(oct_source), "-o", str(built_oct)],
            env=compile_environment,
            check=False,
        )
        combined = result.stdout + result.stderr
        if result.returncode != 0 or not built_oct.is_file():
            raise RuntimeErrorWithContext(
                f"packaged mkoctfile .oct build failed ({result.returncode})\n{combined}"
            )
        description = run(["file", "-b", str(built_oct)]).stdout.strip()
        if "Mach-O" not in description or ARCHITECTURE not in description or other_architecture in description:
            raise RuntimeErrorWithContext(
                f"packaged mkoctfile produced unexpected .oct module: {description}"
            )
        bad_oct_dependencies = [
            dependency
            for dependency in linked_libraries(built_oct)
            if dependency.startswith(HOMEBREW_PREFIXES)
            or dependency.startswith("/private/tmp/")
            or dependency.startswith("/Users/runner/")
        ]
        if bad_oct_dependencies:
            raise RuntimeErrorWithContext(
                "packaged mkoctfile produced .oct with external load paths: "
                + ", ".join(bad_oct_dependencies)
            )
        bad_oct_rpaths = [
            entry
            for entry in rpaths(built_oct)
            if entry.startswith(HOMEBREW_PREFIXES)
            or entry.startswith("/private/tmp/")
            or entry.startswith("/Users/runner/")
        ]
        if bad_oct_rpaths:
            raise RuntimeErrorWithContext(
                "packaged mkoctfile produced .oct with external rpaths: "
                + ", ".join(bad_oct_rpaths)
            )

        octave_cli = (root / "bin/octave-cli").resolve()
        executable_dir = root / "bin"
        inherited_rpaths = tuple(
            expanded_rpaths(
                octave_cli,
                root=root,
                configured_prefix=root,
                executable_dir=executable_dir,
            )
        )
        unresolved_mex_dependencies: list[str] = []
        for dependency in linked_libraries(built_mex):
            if is_system_dependency(dependency):
                continue
            try:
                target = resolve_dependency(
                    dependency,
                    source_image=built_mex,
                    root=root,
                    configured_prefix=root,
                    executable_dir=executable_dir,
                    inherited_rpaths=inherited_rpaths,
                )
            except RuntimeErrorWithContext as exc:
                unresolved_mex_dependencies.append(str(exc))
                continue
            if not path_is_within(target, root):
                unresolved_mex_dependencies.append(
                    f"{dependency} resolves outside runtime: {target}"
                )
        if unresolved_mex_dependencies:
            raise RuntimeErrorWithContext(
                "packaged mkoctfile produced MEX with unresolved runtime dependencies:\n"
                + "\n".join(unresolved_mex_dependencies)
            )
        unresolved_oct_dependencies: list[str] = []
        for dependency in linked_libraries(built_oct):
            if is_system_dependency(dependency):
                continue
            try:
                target = resolve_dependency(
                    dependency,
                    source_image=built_oct,
                    root=root,
                    configured_prefix=root,
                    executable_dir=executable_dir,
                    inherited_rpaths=inherited_rpaths,
                )
            except RuntimeErrorWithContext as exc:
                unresolved_oct_dependencies.append(str(exc))
                continue
            if not path_is_within(target, root):
                unresolved_oct_dependencies.append(
                    f"{dependency} resolves outside runtime: {target}"
                )
        if unresolved_oct_dependencies:
            raise RuntimeErrorWithContext(
                "packaged mkoctfile produced .oct with unresolved runtime dependencies:\n"
                + "\n".join(unresolved_oct_dependencies)
            )

        mex_expression = (
            f"addpath('{temp_root.as_posix()}');"
            "y=octave_runtime_mex_probe(41);assert(y==42);"
            "disp('MACOS_RUNTIME_MEX_SMOKE=pass')"
        )
        result = run([str(launcher), "--quiet", "--eval", mex_expression], env=environment, check=False)
        combined = result.stdout + result.stderr
        if result.returncode != 0 or "MACOS_RUNTIME_MEX_SMOKE=pass" not in combined:
            raise RuntimeErrorWithContext(
                f"MEX relocation smoke failed ({result.returncode})\n{combined}"
            )
        oct_expression = (
            f"addpath('{temp_root.as_posix()}');"
            "y=octave_runtime_oct_probe(41);assert(y==42);"
            "disp('MACOS_RUNTIME_OCT_SMOKE=pass')"
        )
        result = run([str(launcher), "--quiet", "--eval", oct_expression], env=environment, check=False)
        combined = result.stdout + result.stderr
        if result.returncode != 0 or "MACOS_RUNTIME_OCT_SMOKE=pass" not in combined:
            raise RuntimeErrorWithContext(
                f".oct relocation smoke failed ({result.returncode})\n{combined}"
            )


def verify_tree(root: Path, expected_profile: str, smoke: bool) -> dict[str, object]:
    root = root.resolve()
    manifest_path = root / MANIFEST_NAME
    if not manifest_path.is_file():
        raise RuntimeErrorWithContext(f"runtime manifest is missing: {manifest_path}")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    verify_manifest_identity(manifest, expected_profile)
    if expected_profile == RUNNER_PROFILE:
        verify_runner_layout(root, manifest)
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
        run_smoke(root, expected_profile)
    return manifest


def verify_archive(archive: Path, expected_profile: str, smoke: bool) -> None:
    archive = archive.resolve()
    if not archive.is_file():
        raise RuntimeErrorWithContext(f"archive is missing: {archive}")
    tar_command = shutil.which("gtar") or shutil.which("tar")
    if tar_command is None:
        raise RuntimeErrorWithContext("tar command is missing")
    with tempfile.TemporaryDirectory(prefix="octave-runtime-macos-archive-") as temp:
        root = Path(temp)
        run([tar_command, "-xf", str(archive), "-C", str(root)])
        verify_tree(root, expected_profile, smoke)


def remove_required_runner_path(root: Path, relative: Path) -> None:
    path = root / relative
    if path.is_symlink() or path.is_file():
        path.unlink()
        return
    if path.is_dir():
        shutil.rmtree(path)
        return
    raise RuntimeErrorWithContext(f"expected runner-pruned path is missing: {relative.as_posix()}")


def prepare_runner(args: argparse.Namespace) -> int:
    source = args.runtime_root.resolve()
    runner = args.runner_root.resolve()
    if source == runner:
        raise RuntimeErrorWithContext("runner root must differ from the full runtime root")
    if runner.exists():
        raise RuntimeErrorWithContext(f"runner root already exists: {runner}")

    source_manifest = verify_tree(source, PROFILE, False)
    source_manifest_path = source / MANIFEST_NAME
    source_entries = source_manifest.get("files")
    if not isinstance(source_entries, list):
        raise RuntimeErrorWithContext("full runtime manifest files list is missing")

    shutil.copytree(source, runner, symlinks=True)
    prune_paths = (
        Path("include"),
        Path(f"share/octave/{OCTAVE_VERSION}/etc/doc-cache"),
        Path(f"share/octave/{OCTAVE_VERSION}/etc/built-in-docstrings"),
        Path("bin/mkoctfile"),
        Path(f"bin/mkoctfile-{OCTAVE_VERSION}"),
        Path("bin/octave-config"),
        Path(f"bin/octave-config-{OCTAVE_VERSION}"),
        Path(f"libexec/octave-minimal-runtime/mkoctfile-{OCTAVE_VERSION}.real"),
        Path(f"libexec/octave-minimal-runtime/octave-config-{OCTAVE_VERSION}.real"),
        Path("share/octave-minimal-runtime/qualification/octave_runtime_mex_probe.c"),
        Path("share/octave-minimal-runtime/qualification/octave_runtime_oct_probe.cc"),
    )
    for relative in prune_paths:
        remove_required_runner_path(runner, relative)

    sdk_real_dir = runner / "libexec/octave-minimal-runtime"
    if sdk_real_dir.exists():
        remaining = sorted(path.name for path in sdk_real_dir.iterdir())
        if remaining:
            raise RuntimeErrorWithContext(
                "runner SDK libexec directory contains unexpected entries: " + ", ".join(remaining)
            )
        sdk_real_dir.rmdir()
    libexec_dir = runner / "libexec"
    if libexec_dir.exists() and not any(libexec_dir.iterdir()):
        libexec_dir.rmdir()

    entries = manifest_entries(runner)
    runner_paths = {str(entry["path"]) for entry in entries}
    removed_entries = [
        entry
        for entry in source_entries
        if isinstance(entry, dict) and str(entry.get("path", "")) not in runner_paths
    ]
    removed_files = [entry for entry in removed_entries if entry.get("type") == "file"]
    removed_symlinks = [entry for entry in removed_entries if entry.get("type") == "symlink"]
    removed_directories = [entry for entry in removed_entries if entry.get("type") == "directory"]

    runner_manifest = dict(source_manifest)
    runner_manifest["profile"] = RUNNER_PROFILE
    runner_manifest["runner_parent_profile"] = PROFILE
    runner_manifest["source_runtime_manifest_sha256"] = sha256_file(source_manifest_path)
    layout = dict(source_manifest.get("runtime_layout", {}))
    layout.pop("mkoctfile", None)
    layout.pop("octave_config", None)
    runner_manifest["runtime_layout"] = layout
    runner_manifest["runner_pruning"] = {
        "removed_files": len(removed_files),
        "removed_symlinks": len(removed_symlinks),
        "removed_directories": len(removed_directories),
        "removed_bytes": sum(int(entry.get("bytes", 0)) for entry in removed_files),
        "rules": [relative.as_posix() for relative in prune_paths],
    }
    runner_manifest["files"] = entries
    runner_manifest.update(payload_totals(entries))
    macho_minos = source_manifest.get("macho_minos")
    if isinstance(macho_minos, dict):
        filtered_minos = {path: value for path, value in macho_minos.items() if path in runner_paths}
        runner_manifest["macho_minos"] = filtered_minos
        runner_manifest["observed_max_macos_minos"] = (
            max(filtered_minos.values(), key=version_tuple) if filtered_minos else None
        )
    (runner / MANIFEST_NAME).write_text(
        json.dumps(runner_manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )

    verified = verify_tree(runner, RUNNER_PROFILE, False)
    pruning = verified["runner_pruning"]
    print("runner_prepare=pass")
    print(f"runner_files={verified['payload_files']}")
    print(f"runner_bytes={verified['payload_bytes']}")
    print(f"runner_removed_files={pruning['removed_files']}")
    print(f"runner_removed_bytes={pruning['removed_bytes']}")
    return 0


def prepare(args: argparse.Namespace) -> int:
    root = args.runtime_root.resolve()
    if not root.is_dir():
        raise RuntimeErrorWithContext(f"runtime root is missing: {root}")
    require_commands(["codesign", "file", "install_name_tool", "otool", "strip", "sw_vers", "xcodebuild"])
    if (args.profile == QT_PROFILE) != (args.qt_platform_plugin is not None):
        raise RuntimeErrorWithContext("--qt-platform-plugin is required for the Qt profile only")
    edges, dependency_provenance = stage_dependency_closure(
        root,
        Path(args.configured_prefix),
        args.qt_platform_plugin,
        args.private_dependency_prefix,
    )
    patch_dependency_closure(root, edges)
    sanitized_prefix_files = sanitize_configured_prefix(root, args.configured_prefix)
    sanitized_private_prefix_files = sanitize_private_dependency_prefixes(
        root, args.private_dependency_prefix
    )
    stripped_files, stripped_bytes = strip_runtime_machos(root)
    ensure_internal_symlinks(root)
    audit_architecture(root)
    audit_loader_metadata(root)
    audit_dependency_resolution(root)
    minos = audit_deployment_target(root, args.deployment_target)
    scan_forbidden_prefixes(
        root,
        [
            *args.forbidden_prefix,
            *(str(prefix.resolve()) for prefix in args.private_dependency_prefix),
        ],
        octave_source_prefix=args.octave_source_prefix,
    )
    ad_hoc_sign(root)
    verify_codesign(root)
    manifest = write_manifest(args, dependency_provenance, minos)
    print("runtime_prepare=pass")
    print(f"runtime_stripped_files={stripped_files}")
    print(f"runtime_stripped_bytes={stripped_bytes}")
    print(f"sanitized_configured_prefix_files={sanitized_prefix_files}")
    print(f"sanitized_private_prefix_files={sanitized_private_prefix_files}")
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


def octave_version_arg(value: str) -> str:
    if re.fullmatch(r"\d+\.\d+\.\d+", value) is None:
        raise argparse.ArgumentTypeError(f"invalid Octave version: {value}")
    return value


def apply_octave_version(version: str) -> None:
    global OCTAVE_VERSION, OCTAVE_LIBRARY_DIR, OCTAVE_EXECUTABLE_RPATH
    OCTAVE_VERSION = version
    OCTAVE_LIBRARY_DIR = Path("lib/octave") / version
    OCTAVE_EXECUTABLE_RPATH = f"@executable_path/../{OCTAVE_LIBRARY_DIR.as_posix()}"


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)
    prepare_parser = subparsers.add_parser(
        "prepare", help="stage Mach-O closure, relocate, sign, and write manifest"
    )
    prepare_parser.add_argument("--runtime-root", type=Path, required=True)
    prepare_parser.add_argument(
        "--octave-version", default=OCTAVE_VERSION, type=octave_version_arg
    )
    prepare_parser.add_argument("--source-url", required=True)
    prepare_parser.add_argument("--source-archive", required=True)
    prepare_parser.add_argument("--source-sha256", required=True)
    prepare_parser.add_argument("--configured-prefix", required=True)
    prepare_parser.add_argument("--profile", choices=(PROFILE, QT_PROFILE), default=PROFILE)
    prepare_parser.add_argument("--qt-platform-plugin", type=Path)
    prepare_parser.add_argument("--deployment-target", required=True)
    prepare_parser.add_argument("--configure-args-file", type=Path)
    prepare_parser.add_argument("--arpack-provenance-file", type=Path, required=True)
    prepare_parser.add_argument("--openblas-provenance-file", type=Path)
    prepare_parser.add_argument(
        "--private-dependency-prefix", type=Path, action="append", default=[]
    )
    prepare_parser.add_argument("--forbidden-prefix", action="append", default=[])
    prepare_parser.add_argument("--octave-source-prefix")
    prepare_parser.set_defaults(func=prepare)
    runner_parser = subparsers.add_parser(
        "prepare-runner", help="derive a headless runner tree without packaged SDK/build surfaces"
    )
    runner_parser.add_argument("--runtime-root", type=Path, required=True)
    runner_parser.add_argument("--runner-root", type=Path, required=True)
    runner_parser.add_argument(
        "--octave-version", default=OCTAVE_VERSION, type=octave_version_arg
    )
    runner_parser.set_defaults(func=prepare_runner)
    verify_parser = subparsers.add_parser("verify", help="verify runtime tree and optional archive")
    verify_parser.add_argument("--runtime-root", type=Path, required=True)
    verify_parser.add_argument(
        "--octave-version", default=OCTAVE_VERSION, type=octave_version_arg
    )
    verify_parser.add_argument("--expected-profile", default=PROFILE)
    verify_parser.add_argument("--archive", type=Path)
    verify_parser.add_argument("--smoke", action="store_true")
    verify_parser.set_defaults(func=verify)
    return parser


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()
    apply_octave_version(args.octave_version)
    try:
        return int(args.func(args))
    except RuntimeErrorWithContext as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
