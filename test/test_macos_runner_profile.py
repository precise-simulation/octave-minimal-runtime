from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock


MODULE_PATH = Path(__file__).resolve().parents[1] / "util" / "macos_runtime_tool.py"
SPEC = importlib.util.spec_from_file_location("macos_runtime_tool", MODULE_PATH)
assert SPEC is not None and SPEC.loader is not None
macos_runtime_tool = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = macos_runtime_tool
SPEC.loader.exec_module(macos_runtime_tool)


class MacosRunnerProfileTests(unittest.TestCase):
    def make_runner_tree(self, root: Path) -> dict[str, object]:
        qualification = root / "share" / "octave-minimal-runtime" / "qualification"
        qualification.mkdir(parents=True)
        (qualification / "octave_runtime_mex_probe.mex").write_bytes(b"mex")
        (root / "bin").mkdir()
        (root / "bin" / "octave-cli").write_bytes(b"octave")
        return {
            "profile": macos_runtime_tool.RUNNER_PROFILE,
            "runner_parent_profile": macos_runtime_tool.PROFILE,
            "runtime_layout": {
                "launcher": "bin/octave-runtime",
                "octave_cli": "bin/octave-cli",
                "dependency_dir": "lib/runtime-deps",
                "qualification_dir": "share/octave-minimal-runtime/qualification",
            },
        }

    def test_runner_layout_accepts_runtime_only_tree(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            manifest = self.make_runner_tree(root)

            macos_runtime_tool.verify_runner_layout(root, manifest)

    def test_runner_layout_rejects_sdk_surface(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            manifest = self.make_runner_tree(root)
            (root / "include").mkdir()

            with self.assertRaisesRegex(
                macos_runtime_tool.RuntimeErrorWithContext,
                "retained SDK/build surfaces",
            ):
                macos_runtime_tool.verify_runner_layout(root, manifest)

    def test_runner_layout_rejects_help_databases(self) -> None:
        for name in ("doc-cache", "built-in-docstrings"):
            with self.subTest(name=name), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                manifest = self.make_runner_tree(root)
                help_db = root / "share" / "octave" / macos_runtime_tool.OCTAVE_VERSION / "etc" / name
                help_db.parent.mkdir(parents=True)
                help_db.write_bytes(b"help")
                with self.assertRaisesRegex(
                    macos_runtime_tool.RuntimeErrorWithContext,
                    "retained SDK/build surfaces",
                ):
                    macos_runtime_tool.verify_runner_layout(root, manifest)

    def test_runner_layout_requires_packaged_mex(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            manifest = self.make_runner_tree(root)
            (root / "share" / "octave-minimal-runtime" / "qualification" / "octave_runtime_mex_probe.mex").unlink()

            with self.assertRaisesRegex(
                macos_runtime_tool.RuntimeErrorWithContext,
                "packaged MEX probe is missing",
            ):
                macos_runtime_tool.verify_runner_layout(root, manifest)

    def test_remove_required_runner_path_handles_file_and_directory(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            file_path = root / "bin" / "mkoctfile"
            file_path.parent.mkdir()
            file_path.write_bytes(b"wrapper")
            include = root / "include" / "octave"
            include.mkdir(parents=True)
            (include / "mex.h").write_bytes(b"header")

            macos_runtime_tool.remove_required_runner_path(root, Path("bin/mkoctfile"))
            macos_runtime_tool.remove_required_runner_path(root, Path("include"))

            self.assertFalse(file_path.exists())
            self.assertFalse((root / "include").exists())

    def test_prepare_runner_prunes_sdk_and_rewrites_manifest(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp) / "full"
            runner = Path(temp) / "runner"
            qualification = source / "share" / "octave-minimal-runtime" / "qualification"
            sdk_dir = source / "libexec" / "octave-minimal-runtime"
            include = source / "include" / "octave-11.3.0" / "octave"
            for directory in (qualification, sdk_dir, include, source / "bin"):
                directory.mkdir(parents=True, exist_ok=True)
            (source / "bin" / "octave-cli").write_bytes(b"octave")
            (source / "bin" / "octave-runtime").write_bytes(b"launcher")
            for name in ("mkoctfile", "mkoctfile-11.3.0", "octave-config", "octave-config-11.3.0"):
                (source / "bin" / name).write_bytes(b"wrapper")
            (sdk_dir / "mkoctfile-11.3.0.real").write_bytes(b"real-mkoctfile")
            (sdk_dir / "octave-config-11.3.0.real").write_bytes(b"real-octave-config")
            (include / "mex.h").write_bytes(b"header")
            (qualification / "octave_runtime_mex_probe.c").write_bytes(b"source")
            (qualification / "octave_runtime_oct_probe.cc").write_bytes(b"source")
            (qualification / "octave_runtime_mex_probe.mex").write_bytes(b"mex")
            help_dir = source / "share" / "octave" / macos_runtime_tool.OCTAVE_VERSION / "etc"
            help_dir.mkdir(parents=True)
            for name in ("doc-cache", "built-in-docstrings"):
                (help_dir / name).write_bytes(b"help database")

            source_entries = macos_runtime_tool.manifest_entries(source)
            source_manifest: dict[str, object] = {
                "format_version": 1,
                "artifact": macos_runtime_tool.ARTIFACT,
                "platform": macos_runtime_tool.PLATFORM,
                "architecture": macos_runtime_tool.ARCHITECTURE,
                "profile": macos_runtime_tool.PROFILE,
                "octave_version": macos_runtime_tool.OCTAVE_VERSION,
                "runtime_layout": {
                    "launcher": "bin/octave-runtime",
                    "octave_cli": "bin/octave-cli",
                    "mkoctfile": "bin/mkoctfile",
                    "octave_config": "bin/octave-config",
                    "dependency_dir": "lib/runtime-deps",
                    "qualification_dir": "share/octave-minimal-runtime/qualification",
                },
                "macho_minos": {},
                "observed_max_macos_minos": None,
                "files": source_entries,
                **macos_runtime_tool.payload_totals(source_entries),
            }
            (source / "runtime-manifest.json").write_text(
                json.dumps(source_manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8"
            )

            def fake_verify(root: Path, expected_profile: str, smoke: bool) -> dict[str, object]:
                if root.resolve() == source.resolve():
                    self.assertEqual(expected_profile, macos_runtime_tool.PROFILE)
                    return source_manifest
                manifest = json.loads((root / "runtime-manifest.json").read_text(encoding="utf-8"))
                self.assertEqual(expected_profile, macos_runtime_tool.RUNNER_PROFILE)
                macos_runtime_tool.verify_runner_layout(root, manifest)
                return manifest

            args = macos_runtime_tool.argparse.Namespace(
                runtime_root=source,
                runner_root=runner,
                octave_version=macos_runtime_tool.OCTAVE_VERSION,
            )
            with mock.patch.object(macos_runtime_tool, "verify_tree", side_effect=fake_verify):
                self.assertEqual(macos_runtime_tool.prepare_runner(args), 0)

            manifest = json.loads((runner / "runtime-manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest["profile"], macos_runtime_tool.RUNNER_PROFILE)
            self.assertEqual(manifest["runner_parent_profile"], macos_runtime_tool.PROFILE)
            self.assertGreater(manifest["runner_pruning"]["removed_bytes"], 0)
            self.assertFalse((runner / "include").exists())
            for name in ("doc-cache", "built-in-docstrings"):
                self.assertTrue((help_dir / name).is_file())
                self.assertFalse((runner / "share" / "octave" / macos_runtime_tool.OCTAVE_VERSION / "etc" / name).exists())
            self.assertFalse((runner / "libexec" / "octave-minimal-runtime").exists())
            self.assertTrue(
                (runner / "share" / "octave-minimal-runtime" / "qualification" / "octave_runtime_mex_probe.mex").is_file()
            )


if __name__ == "__main__":
    unittest.main()
