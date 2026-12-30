from __future__ import annotations

from pathlib import Path
import shutil
import subprocess
import unittest


REPO_ROOT = Path(__file__).resolve().parents[1]
BASE_ARGS = [
    "bash",
    "util/build_octave_runtime_linux.sh",
    "--source-dir", "source",
    "--build-dir", "build",
    "--destination", "destination",
    "--source-archive", "octave-11.3.0.tar.xz",
    "--source-sha256", "0" * 64,
    "--build-image", "image",
    "--glibc-baseline", "2.35",
]


class LinuxCompilerExperimentTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        if shutil.which("bash") is None:
            raise unittest.SkipTest("bash is not available")

    def test_rejects_unknown_compiler_experiment(self) -> None:
        result = subprocess.run(
            BASE_ARGS + ["--compiler-experiment", "bogus"],
            cwd=REPO_ROOT,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("must be none, min-size, or section-gc", result.stderr)

    def test_experiments_are_headless_only(self) -> None:
        for experiment in ("min-size", "section-gc"):
            with self.subTest(experiment=experiment):
                result = subprocess.run(
                    BASE_ARGS + ["--compiler-experiment", experiment, "--graphics-support"],
                    cwd=REPO_ROOT,
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertEqual(result.returncode, 2)
                self.assertIn("headless-only", result.stderr)


if __name__ == "__main__":
    unittest.main()
