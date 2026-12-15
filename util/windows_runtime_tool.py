#!/usr/bin/env python3
"""Assemble and audit a relocatable Windows Octave runtime from a source build."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
from collections import deque
from pathlib import Path


ARTIFACT = "octave-minimal-runtime-win-x64"
PE_SUFFIXES = {".exe", ".dll", ".oct", ".mex"}
SOURCE_DATE_EPOCH = "1780272000"
PRUNED_SHARE_SUFFIXES = {
    ".cc-tst",
    ".css",
    ".html",
    ".ico",
    ".ipynb",
    ".log",
    ".ofig",
    ".qch",
    ".qhc",
    ".svg",
    ".texi",
    ".tst",
    ".txi",
}
UNSUPPORTED_OCT_MODULES = {
    "__delaunayn__.oct",
    "__fltk_uigetfile__.oct",
    "__glpk__.oct",
    "__init_fltk__.oct",
    "__init_gnuplot__.oct",
    "__ode15__.oct",
    "__voronoi__.oct",
    "audiodevinfo.oct",
    "audioread.oct",
    "convhulln.oct",
}
SYSTEM_DLLS = {
    "advapi32.dll",
    "bcrypt.dll",
    "comctl32.dll",
    "comdlg32.dll",
    "combase.dll",
    "crypt32.dll",
    "cryptnet.dll",
    "dbghelp.dll",
    "dhcpcsvc.dll",
    "dnsapi.dll",
    "dwmapi.dll",
    "gdi32.dll",
    "glu32.dll",
    "imm32.dll",
    "iphlpapi.dll",
    "kernel32.dll",
    "kernelbase.dll",
    "mpr.dll",
    "msvcrt.dll",
    "mswsock.dll",
    "ncrypt.dll",
    "netapi32.dll",
    "normaliz.dll",
    "ntdll.dll",
    "oleacc.dll",
    "ole32.dll",
    "oleaut32.dll",
    "opengl32.dll",
    "powrprof.dll",
    "psapi.dll",
    "rpcrt4.dll",
    "secur32.dll",
    "setupapi.dll",
    "shcore.dll",
    "shell32.dll",
    "shlwapi.dll",
    "ucrtbase.dll",
    "user32.dll",
    "userenv.dll",
    "version.dll",
    "winhttp.dll",
    "winmm.dll",
    "winspool.drv",
    "wintrust.dll",
    "wldap32.dll",
    "ws2_32.dll",
    "wsock32.dll",
}
IMPORT_RE = re.compile(r"^\s*DLL Name:\s*(\S+)\s*$", re.IGNORECASE)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def run_checked(
    command: list[str], *, env: dict[str, str] | None = None
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        command,
        check=True,
        env=env,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )


def pe_imports(objdump: Path, path: Path) -> list[str]:
    output = run_checked([str(objdump), "-p", str(path)]).stdout
    imports: list[str] = []
    for line in output.splitlines():
        match = IMPORT_RE.match(line)
        if match:
            imports.append(match.group(1).lower())
    return sorted(set(imports))


def is_system_import(name: str) -> bool:
    lower = name.lower()
    if lower.startswith("api-ms-win-") or lower.startswith("ext-ms-win-"):
        return True
    return lower in SYSTEM_DLLS


def prune_tree(runtime_mingw: Path, octave_version: str) -> tuple[list[str], int]:
    for relative in (
        "include",
        "share/doc",
        "share/info",
        "share/man",
        "share/applications",
        "share/icons",
        "share/metainfo",
        f"share/octave/{octave_version}/doc",
        f"share/octave/{octave_version}/etc/tests",
        f"share/octave/{octave_version}/fonts",
        f"share/octave/{octave_version}/locale",
        "share/octave/packages",
        "lib/octave/packages",
        "lib/pkgconfig",
        "lib/cmake",
    ):
        shutil.rmtree(runtime_mingw / relative, ignore_errors=True)

    for relative in (
        f"share/octave/{octave_version}/etc/CITATION",
        f"share/octave/{octave_version}/etc/NEWS",
        f"share/octave/{octave_version}/etc/built-in-docstrings",
        f"share/octave/{octave_version}/etc/doc-cache",
        "share/octave/site/api-v61/octave_packages",
    ):
        try:
            (runtime_mingw / relative).unlink()
        except FileNotFoundError:
            pass

    for path in list(runtime_mingw.rglob("*")):
        if not path.is_file():
            continue
        if path.suffix.lower() in {".a", ".la"}:
            path.unlink()
            continue
        try:
            relative = path.relative_to(runtime_mingw / "share" / "octave")
        except ValueError:
            continue
        if relative and path.suffix.lower() in PRUNED_SHARE_SUFFIXES:
            path.unlink()

    bin_dir = runtime_mingw / "bin"
    if bin_dir.is_dir():
        for path in list(bin_dir.iterdir()):
            if not path.is_file():
                continue
            lower_name = path.name.lower()
            if lower_name == "octave-cli.exe" or path.suffix.lower() == ".dll":
                continue
            path.unlink()

    oct_root = runtime_mingw / "lib" / "octave" / octave_version / "oct" / "x86_64-w64-mingw32"
    pruned: list[str] = []
    pruned_bytes = 0
    if oct_root.is_dir():
        for name in sorted(UNSUPPORTED_OCT_MODULES):
            path = oct_root / name
            if path.is_file():
                pruned.append(name)
                pruned_bytes += path.stat().st_size
                path.unlink()

        registry = oct_root / "PKG_ADD"
        if registry.is_file() and pruned:
            lines = registry.read_text(encoding="utf-8", errors="replace").splitlines()
            filtered = []
            for line in lines:
                if any(name in line for name in pruned):
                    continue
                if "__init_fltk__.oct" in pruned and 'register_graphics_toolkit ("fltk")' in line:
                    continue
                if "__init_gnuplot__.oct" in pruned and "__have_gnuplot__" in line:
                    continue
                filtered.append(line)
            registry.write_text("\n".join(filtered) + "\n", encoding="utf-8", newline="\n")

    return pruned, pruned_bytes


def strip_runtime(strip: Path, runtime_mingw: Path) -> None:
    strip_env = os.environ.copy()
    strip_env["SOURCE_DATE_EPOCH"] = SOURCE_DATE_EPOCH
    for path in sorted(runtime_mingw.rglob("*")):
        if not path.is_file() or path.suffix.lower() not in PE_SUFFIXES:
            continue
        run_checked([str(strip), "--strip-unneeded", str(path)], env=strip_env)


def forbidden_prefix_variants(prefix: str) -> list[bytes]:
    text = prefix.rstrip("/\\")
    variants = {text, text.replace("\\", "/")}
    match = re.match(r"^([A-Za-z]):[\\/](.*)$", text)
    if match:
        drive, rest = match.groups()
        variants.add(f"/{drive.lower()}/{rest.replace('\\', '/')}")
    encoded: set[bytes] = set()
    for variant in variants:
        lower = variant.lower()
        encoded.add(lower.encode("utf-8"))
        encoded.add(lower.encode("utf-16le"))
    return sorted(encoded, key=len, reverse=True)


def audit_forbidden_prefixes(runtime_mingw: Path, prefixes: list[str]) -> None:
    needles = [
        (prefix, needle)
        for prefix in prefixes
        for needle in forbidden_prefix_variants(prefix)
        if needle
    ]
    if not needles:
        return
    for path in sorted(p for p in runtime_mingw.rglob("*") if p.is_file()):
        data = path.read_bytes().lower()
        for prefix, needle in needles:
            if needle in data:
                relative = path.relative_to(runtime_mingw).as_posix()
                raise RuntimeError(
                    f"runtime file {relative!r} contains forbidden build prefix {prefix!r}"
                )


def resolve_dependency_closure(
    objdump: Path,
    runtime_mingw: Path,
    dependency_bins: list[Path],
) -> tuple[dict[str, list[str]], list[str]]:
    bin_dir = runtime_mingw / "bin"
    bin_dir.mkdir(parents=True, exist_ok=True)
    dependency_index: dict[str, Path] = {}
    preinstalled_dlls: dict[str, Path] = {}
    for candidate in bin_dir.iterdir():
        if candidate.is_file() and candidate.suffix.lower() == ".dll":
            preinstalled_dlls[candidate.name.lower()] = candidate
            dependency_index.setdefault(candidate.name.lower(), candidate)
    external_index: dict[str, Path] = {}
    for directory in dependency_bins:
        if not directory.is_dir():
            continue
        for candidate in directory.iterdir():
            if candidate.is_file() and candidate.suffix.lower() == ".dll":
                name = candidate.name.lower()
                previous = external_index.get(name)
                if previous is not None and sha256_file(previous) != sha256_file(candidate):
                    raise RuntimeError(
                        f"conflicting dependency DLL providers for {name!r}: "
                        f"{previous} and {candidate}"
                    )
                external_index.setdefault(name, candidate)
                dependency_index.setdefault(name, candidate)

    queue: deque[Path] = deque(
        path
        for path in runtime_mingw.rglob("*")
        if path.is_file() and path.suffix.lower() in {".exe", ".oct", ".mex"}
    )
    scanned: set[Path] = set()
    imports_by_path: dict[str, list[str]] = {}
    system_imports: set[str] = set()

    while queue:
        path = queue.popleft().resolve()
        if path in scanned:
            continue
        scanned.add(path)
        imports = pe_imports(objdump, path)
        imports_by_path[path.relative_to(runtime_mingw.resolve()).as_posix()] = imports
        for name in imports:
            packaged = bin_dir / name
            if packaged.is_file():
                queue.append(packaged)
                continue
            if is_system_import(name):
                system_imports.add(name)
                continue
            source = dependency_index.get(name)
            if source is not None:
                target = bin_dir / source.name
                shutil.copy2(source, target)
                queue.append(target)
                continue
            raise RuntimeError(f"unresolved PE import {name!r} required by {path}")

    for dll in preinstalled_dlls.values():
        if dll.resolve() not in scanned:
            dll.unlink()

    return imports_by_path, sorted(system_imports)


def validate_schannel_curl(runtime_mingw: Path, expected_curl_dll: Path | None) -> tuple[str, str]:
    if expected_curl_dll is None:
        raise RuntimeError("Schannel runtime assembly requires --expected-curl-dll")
    expected = expected_curl_dll.resolve()
    if not expected.is_file():
        raise RuntimeError(f"expected Schannel libcurl DLL is missing: {expected}")
    candidates = sorted(
        path
        for path in (runtime_mingw / "bin").iterdir()
        if path.is_file() and path.name.lower().startswith("libcurl") and path.suffix.lower() == ".dll"
    )
    if len(candidates) != 1:
        raise RuntimeError(
            "Schannel runtime must contain exactly one reachable libcurl DLL, "
            f"found {[path.name for path in candidates]}"
        )
    packaged = candidates[0]
    if packaged.name.lower() != expected.name.lower():
        raise RuntimeError(
            f"Schannel runtime selected {packaged.name!r}, expected private provider {expected.name!r}"
        )
    expected_hash = sha256_file(expected)
    if sha256_file(packaged) != expected_hash:
        raise RuntimeError(
            f"Schannel runtime libcurl {packaged.name!r} does not match private provider {expected}"
        )
    return packaged.name, expected_hash


def write_manifest(
    destination: Path,
    octave_version: str,
    source_sha256: str,
    toolchain_sha256: str,
    curl_mode: str,
    curl_version: str,
    curl_source_sha256: str,
    curl_runtime_dll: str,
    curl_provider_sha256: str,
    fft_backend: str,
    configure_args_file: Path,
    toolchain_provenance_file: Path,
    pruned_modules: list[str],
    pruned_module_bytes: int,
    imports_by_path: dict[str, list[str]],
    system_imports: list[str],
) -> None:
    runtime_mingw = destination / "mingw64"
    files = []
    for path in sorted((p for p in runtime_mingw.rglob("*") if p.is_file()), key=lambda p: p.as_posix()):
        files.append(
            {
                "path": path.relative_to(runtime_mingw).as_posix(),
                "bytes": path.stat().st_size,
                "sha256": sha256_file(path),
            }
        )
    payload_bytes = sum(entry["bytes"] for entry in files)
    native_bin_files = sum(
        1
        for path in (runtime_mingw / "bin").iterdir()
        if path.is_file() and path.suffix.lower() in {".dll", ".exe"}
    )
    configure_args = configure_args_file.read_text(encoding="utf-8").splitlines()
    fft_requested_backend = "fftw" if fft_backend == "fftw" else "fftpack"
    fft_contract = "available" if fft_backend == "fftw" else "unavailable-in-pinned-octave-11.3.0"
    manifest = {
        "format_version": 1,
        "artifact": ARTIFACT,
        "profile": (
            "headless-cli-minimal-nohelp"
            if fft_backend == "fftw"
            else "headless-cli-minimal-nohelp-fftpack-probe"
        ),
        "platform": "win-x64",
        "octave_version": octave_version,
        "source_distribution": f"octave-{octave_version}-source+w64-toolchain",
        "build_kind": "source",
        "octave_source_sha256": source_sha256.lower(),
        "toolchain_distribution_sha256": toolchain_sha256.lower(),
        "curl_mode": curl_mode,
        "curl_version": curl_version or None,
        "curl_source_sha256": curl_source_sha256.lower() if curl_source_sha256 else None,
        "curl_runtime_dll": curl_runtime_dll or None,
        "curl_provider_sha256": curl_provider_sha256 or None,
        "fft_backend": fft_backend,
        "fft_requested_backend": fft_requested_backend,
        "fft_contract": fft_contract,
        "configure_args": configure_args,
        "toolchain_provenance": toolchain_provenance_file.read_text(encoding="utf-8").splitlines(),
        "native_bin_files": native_bin_files,
        "pruned_oct_modules": pruned_modules,
        "pruned_oct_module_bytes": pruned_module_bytes,
        "payload_files": len(files),
        "payload_bytes": payload_bytes,
        "system_imports": system_imports,
        "pe_imports": imports_by_path,
        "files": files,
    }
    manifest_path = destination / "runtime-manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2, sort_keys=False) + "\n", encoding="utf-8", newline="\n")
    print(f"runtime={destination}")
    print(f"octave={octave_version}")
    print(f"curl_mode={curl_mode}")
    print(f"fft_backend={fft_backend}")
    print(f"native_bin_files={native_bin_files}")
    print(f"pruned_oct_modules={len(pruned_modules)}")
    print(f"pruned_oct_module_bytes={pruned_module_bytes}")
    print(f"payload_files={len(files)}")
    print(f"payload_bytes={payload_bytes}")
    print(f"payload_mib={payload_bytes / 1048576:.1f}")
    print(f"manifest={manifest_path}")


def prepare(args: argparse.Namespace) -> None:
    install_root = args.install_root.resolve()
    destination = args.destination.resolve()
    runtime_mingw = destination / "mingw64"
    if (install_root / "mingw64").is_dir():
        raise RuntimeError(
            "--install-root must be the Octave prefix containing bin/lib/share directly, "
            "not an outer runtime directory that already contains mingw64"
        )
    if destination.exists():
        shutil.rmtree(destination)
    destination.mkdir(parents=True)
    shutil.copytree(install_root, runtime_mingw, dirs_exist_ok=True)

    qualification_dir = runtime_mingw / "share" / "octave-minimal-runtime" / "qualification"
    qualification_dir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(args.qualification_mex.resolve(), qualification_dir / "octave_runtime_mex_probe.mex")

    licenses = runtime_mingw / "share" / "licenses"
    licenses.mkdir(parents=True, exist_ok=True)
    shutil.copy2(args.octave_copying.resolve(), licenses / "GNU-Octave-COPYING")

    pruned_modules, pruned_module_bytes = prune_tree(runtime_mingw, args.octave_version)
    dependency_bins = [path.resolve() for path in args.dependency_bin]
    imports_by_path, system_imports = resolve_dependency_closure(
        args.objdump.resolve(), runtime_mingw, dependency_bins
    )
    curl_runtime_dll = ""
    curl_provider_sha256 = ""
    if args.curl_mode == "schannel":
        curl_runtime_dll, curl_provider_sha256 = validate_schannel_curl(
            runtime_mingw, args.expected_curl_dll
        )
    elif args.expected_curl_dll is not None:
        raise RuntimeError("--expected-curl-dll is only valid with --curl-mode schannel")
    forbidden_headless_system_imports = {"opengl32.dll", "glu32.dll"}
    present_headless_system_imports = sorted(
        forbidden_headless_system_imports & set(system_imports)
    )
    if present_headless_system_imports:
        raise RuntimeError(
            "headless source runtime unexpectedly imports native OpenGL DLLs: "
            f"{present_headless_system_imports}"
        )
    strip_runtime(args.strip.resolve(), runtime_mingw)

    # Recompute import metadata after stripping so the manifest describes the final payload.
    imports_by_path = {}
    for path in sorted(runtime_mingw.rglob("*")):
        if path.is_file() and path.suffix.lower() in PE_SUFFIXES:
            imports_by_path[path.relative_to(runtime_mingw).as_posix()] = pe_imports(args.objdump.resolve(), path)

    bin_names = {path.name.lower() for path in (runtime_mingw / "bin").iterdir() if path.is_file()}
    forbidden_headless_prefixes = (
        "qt6",
        "mgwfltknox",
        "libgraphicsmagick",
        "libfontconfig",
        "libfreetype",
        "libgl2ps",
        "libreadline",
    )
    unexpected_headless_dlls = sorted(
        name
        for name in bin_names
        if name.endswith(".dll") and name.startswith(forbidden_headless_prefixes)
    )
    if unexpected_headless_dlls:
        raise RuntimeError(
            "headless source runtime unexpectedly contains graphics/readline DLLs: "
            f"{unexpected_headless_dlls}"
        )
    if args.fft_backend == "fftpack-probe" and any(name.startswith("libfftw") for name in bin_names):
        raise RuntimeError("FFTPACK fallback probe unexpectedly contains FFTW runtime DLLs")
    if args.curl_mode == "schannel":
        forbidden = {"libgnutls-30.dll", "libssh2-1.dll", "libidn2-0.dll"}
        present = sorted(forbidden & bin_names)
        if present:
            raise RuntimeError(f"Schannel variant unexpectedly contains optional curl dependency DLLs: {present}")

    audit_forbidden_prefixes(runtime_mingw, args.forbidden_prefix)

    write_manifest(
        destination,
        args.octave_version,
        args.source_sha256,
        args.toolchain_sha256,
        args.curl_mode,
        args.curl_version,
        args.curl_source_sha256,
        curl_runtime_dll,
        curl_provider_sha256,
        args.fft_backend,
        args.configure_args_file.resolve(),
        args.toolchain_provenance_file.resolve(),
        pruned_modules,
        pruned_module_bytes,
        imports_by_path,
        system_imports,
    )


def parser() -> argparse.ArgumentParser:
    result = argparse.ArgumentParser()
    subparsers = result.add_subparsers(dest="command", required=True)
    prepare_parser = subparsers.add_parser("prepare")
    prepare_parser.add_argument("--install-root", type=Path, required=True)
    prepare_parser.add_argument("--destination", type=Path, required=True)
    prepare_parser.add_argument("--octave-version", required=True)
    prepare_parser.add_argument("--source-sha256", required=True)
    prepare_parser.add_argument("--toolchain-sha256", required=True)
    prepare_parser.add_argument("--curl-mode", choices=("stock", "schannel"), required=True)
    prepare_parser.add_argument("--curl-version", default="")
    prepare_parser.add_argument("--curl-source-sha256", default="")
    prepare_parser.add_argument("--expected-curl-dll", type=Path)
    prepare_parser.add_argument("--fft-backend", choices=("fftw", "fftpack-probe"), required=True)
    prepare_parser.add_argument("--configure-args-file", type=Path, required=True)
    prepare_parser.add_argument("--toolchain-provenance-file", type=Path, required=True)
    prepare_parser.add_argument("--qualification-mex", type=Path, required=True)
    prepare_parser.add_argument("--octave-copying", type=Path, required=True)
    prepare_parser.add_argument("--objdump", type=Path, required=True)
    prepare_parser.add_argument("--strip", type=Path, required=True)
    prepare_parser.add_argument("--dependency-bin", type=Path, action="append", default=[])
    prepare_parser.add_argument("--forbidden-prefix", action="append", default=[])
    prepare_parser.set_defaults(func=prepare)
    return result


def main() -> None:
    args = parser().parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
