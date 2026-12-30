#!/usr/bin/env python3
"""Compare startup and interpreter workloads for two Linux runtimes on one host."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import statistics
import subprocess
import time


BENCH_CODE = r"""
x = 0;
tic;
for i = 1:300000
  x = x + mod(i, 7);
end
t = toc;
assert(x > 0);
fprintf('BENCH_INTERP_SECONDS=%.9f\n', t);

A = reshape(mod(1:250000, 97), 500, 500);
tic;
for k = 1:10
  B = sort(A, 2);
  S = sum(A, 2);
  M = max(A, [], 2);
  C = cumsum(A, 2);
end
t = toc;
assert(size(B, 1) == 500 && size(S, 2) == 1 && all(isfinite(M)) && all(isfinite(C)));
fprintf('BENCH_ARRAY_SECONDS=%.9f\n', t);

s = sprintf('%d,', 1:30000);
tic;
for k = 1:5
  parts = strsplit(s, ',');
  joined = strjoin(parts(1:30000), ',');
  matched = regexprep(joined, '[0-9]+', 'x', 'once');
end
t = toc;
assert(numel(parts) >= 30000 && numel(matched) > 0);
fprintf('BENCH_STRING_SECONDS=%.9f\n', t);
"""
BENCH_METRICS = ("interp", "array", "string")


def runtime_env(home: Path) -> dict[str, str]:
    return {
        "HOME": str(home),
        "PATH": "/usr/bin:/bin",
        "LANG": "C",
        "LC_ALL": "C",
    }


def launcher(root: Path) -> str:
    path = root / "bin" / "octave-runtime"
    if not path.is_file() or not os.access(path, os.X_OK):
        raise SystemExit(f"runtime launcher is missing or not executable: {path}")
    return str(path)


def run_octave(root: Path, code: str, env: dict[str, str]) -> str:
    result = subprocess.run(
        [launcher(root), "--quiet", "--eval", code],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        raise SystemExit(
            f"runtime command failed for {root} (exit {result.returncode}):\n"
            f"{result.stdout}{result.stderr}"
        )
    return result.stdout


def measure_startup(root: Path, env: dict[str, str]) -> float:
    start = time.perf_counter()
    run_octave(root, "assert(1);", env)
    return time.perf_counter() - start


def measure_workloads(root: Path, env: dict[str, str]) -> dict[str, float]:
    output = run_octave(root, BENCH_CODE, env)
    values: dict[str, float] = {}
    for metric in BENCH_METRICS:
        prefix = f"BENCH_{metric.upper()}_SECONDS="
        lines = [line for line in output.splitlines() if line.startswith(prefix)]
        if len(lines) != 1:
            raise SystemExit(f"expected one {prefix} line for {root}: {output!r}")
        values[metric] = float(lines[0][len(prefix):])
    return values


def summarize(name: str, baseline: list[float], experiment: list[float], limit: float) -> dict[str, object]:
    if len(baseline) != len(experiment) or not baseline:
        raise SystemExit(f"invalid sample counts for {name}: {len(baseline)} vs {len(experiment)}")
    baseline_median = statistics.median(baseline)
    experiment_median = statistics.median(experiment)
    ratio = experiment_median / baseline_median
    return {
        "baseline_median": baseline_median,
        "experiment_median": experiment_median,
        "ratio": ratio,
        "baseline_samples": baseline,
        "experiment_samples": experiment,
        "within_budget": ratio <= limit,
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--baseline-root", type=Path, required=True)
    parser.add_argument("--experiment-root", type=Path, required=True)
    parser.add_argument("--evidence-dir", type=Path, required=True)
    parser.add_argument("--startup-samples", type=int, default=9)
    parser.add_argument("--workload-samples", type=int, default=5)
    parser.add_argument("--max-slowdown", type=float, default=1.25)
    args = parser.parse_args()

    args.evidence_dir.mkdir(parents=True, exist_ok=True)
    home = args.evidence_dir / "home"
    home.mkdir(exist_ok=True)
    env = runtime_env(home)
    roots = {"baseline": args.baseline_root, "experiment": args.experiment_root}

    raw: dict[str, dict[str, list[float]]] = {
        "startup": {"baseline": [], "experiment": []},
        **{metric: {"baseline": [], "experiment": []} for metric in BENCH_METRICS},
    }
    for sample in range(args.startup_samples):
        order = ("baseline", "experiment") if sample % 2 == 0 else ("experiment", "baseline")
        for role in order:
            raw["startup"][role].append(measure_startup(roots[role], env))
    for sample in range(args.workload_samples):
        order = ("baseline", "experiment") if sample % 2 == 0 else ("experiment", "baseline")
        for role in order:
            values = measure_workloads(roots[role], env)
            for metric, value in values.items():
                raw[metric][role].append(value)

    metrics = {
        name: summarize(
            name,
            raw[name]["baseline"],
            raw[name]["experiment"],
            args.max_slowdown,
        )
        for name in ("startup", *BENCH_METRICS)
    }
    passed = all(bool(item["within_budget"]) for item in metrics.values())
    report = {
        "max_slowdown_ratio": args.max_slowdown,
        "startup_samples": args.startup_samples,
        "workload_samples": args.workload_samples,
        "metrics": metrics,
        "passed": passed,
    }
    (args.evidence_dir / "performance.json").write_text(
        json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    for name, item in metrics.items():
        print(
            f"LINUX_COMPILER_PERF {name} "
            f"baseline_median={item['baseline_median']:.9f} "
            f"experiment_median={item['experiment_median']:.9f} "
            f"ratio={item['ratio']:.4f} "
            f"within_budget={str(item['within_budget']).lower()}"
        )
    if not passed:
        print(f"error: experiment slowdown exceeds {args.max_slowdown:.2f}x budget")
        return 1
    print("LINUX_COMPILER_PERFORMANCE=pass")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
