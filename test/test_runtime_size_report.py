from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest


MODULE_PATH = Path(__file__).resolve().parents[1] / "util" / "runtime_size_report.py"
SPEC = importlib.util.spec_from_file_location("runtime_size_report", MODULE_PATH)
assert SPEC is not None and SPEC.loader is not None
runtime_size_report = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(runtime_size_report)


class RuntimeSizeReportTests(unittest.TestCase):
    def test_inventory_groups_files_directories_and_native_families(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "bin").mkdir()
            (root / "lib" / "runtime-deps").mkdir(parents=True)
            (root / "bin" / "octave-cli.exe").write_bytes(b"x" * 11)
            (root / "lib" / "runtime-deps" / "libopenblas.0.dylib").write_bytes(b"b" * 23)
            (root / "lib" / "runtime-deps" / "libopenblas.so.0").write_bytes(b"s" * 17)
            (root / "lib" / "runtime-deps" / "libcurl-4.dll").write_bytes(b"c" * 13)

            report = runtime_size_report.inventory(root, 10, 10, 10)

            self.assertEqual(report["payload_bytes"], 64)
            self.assertEqual(report["regular_files"], 4)
            self.assertEqual(report["largest_files"][0]["path"], "lib/runtime-deps/libopenblas.0.dylib")
            directory_totals = {item["name"]: item["bytes"] for item in report["largest_directories"]}
            self.assertEqual(directory_totals["lib/runtime-deps"], 53)
            families = {item["name"]: item for item in report["native_library_families"]}
            self.assertEqual(families["openblas"]["bytes"], 40)
            self.assertEqual(families["openblas"]["files"], 2)
            self.assertEqual(families["curl"]["bytes"], 13)
            extensions = {item["name"]: item for item in report["extensions"]}
            self.assertEqual(extensions[".so"]["bytes"], 17)
            self.assertEqual(extensions[".so"]["files"], 1)

    def test_baseline_comparison_tracks_payload_and_matching_archives(self) -> None:
        report = {
            "runtime": {"payload_bytes": 120},
            "archives": [{"name": "runtime.tar.gz", "bytes": 50}],
        }
        baseline = {
            "runtime": {"payload_bytes": 150},
            "archives": [{"name": "runtime.tar.gz", "bytes": 70}],
        }

        result = runtime_size_report.comparison(report, baseline)

        self.assertIsNotNone(result)
        assert result is not None
        self.assertEqual(result["payload_bytes_delta"], -30)
        self.assertEqual(result["archive_deltas"][0]["bytes_delta"], -20)

    def test_manifest_summary_matches_inventory_without_counting_manifest_itself(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "payload.bin").write_bytes(b"x" * 9)
            (root / "runtime-manifest.json").write_text(
                json.dumps({"payload_bytes": 9, "payload_files": 1}), encoding="utf-8"
            )

            inventory = runtime_size_report.inventory(root, 10, 10, 10)
            summary = runtime_size_report.manifest_summary(root, inventory)

            self.assertEqual(inventory["payload_bytes"], 9)
            self.assertEqual(inventory["regular_files"], 1)
            self.assertEqual(summary, {"payload_bytes": 9, "payload_files": 1, "matches_inventory": True})

    def test_cli_writes_json_and_text(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "runtime"
            root.mkdir()
            (root / "octave-cli").write_bytes(b"x" * 7)
            archive = Path(temp) / "runtime.tar.gz"
            archive.write_bytes(b"z" * 3)
            output_json = Path(temp) / "report.json"
            output_text = Path(temp) / "report.txt"

            old_argv = sys.argv
            sys.argv = [
                str(MODULE_PATH),
                "--runtime-root",
                str(root),
                "--label",
                "test-runtime",
                "--archive",
                str(archive),
                "--output-json",
                str(output_json),
                "--output-text",
                str(output_text),
            ]
            try:
                self.assertEqual(runtime_size_report.main(), 0)
            finally:
                sys.argv = old_argv

            data = json.loads(output_json.read_text(encoding="utf-8"))
            self.assertEqual(data["label"], "test-runtime")
            self.assertEqual(data["runtime"]["payload_bytes"], 7)
            self.assertIn("payload: 7 bytes", output_text.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
