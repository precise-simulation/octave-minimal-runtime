#!/usr/bin/env python3
"""Validate the declared wasm32 numerical ABI qualification contract."""
import json
from pathlib import Path

root = Path(__file__).resolve().parents[1]
profile = json.loads((root / "profiles/wasm-core.json").read_text(encoding="utf-8"))
backend = profile["numerical_backend"]
assert backend["blas"] == "netlib-reference-3.12.1-pending-wasm32-abi-qualification"
assert backend["lapack"] == "netlib-reference-3.12.1-pending-wasm32-abi-qualification"
assert "32-bit" in profile["dependency_notes"]["blas_lapack"]

lock_lines = (root / "util/wasm-deps.lock").read_text(encoding="utf-8").splitlines()
lapack = next(line.split("\t") for line in lock_lines if line.startswith("lapack\t"))
assert lapack[1] == "3.12.1"
assert lapack[3] == "2ca6407a001a474d4d4d35f3a61550156050c48016d949f0da0529c0aa052422"

c_probe = (root / "test/wasm_blas_lapack_abi_smoke.c").read_text(encoding="utf-8")
for token in ("sizeof(int32_t) == 4", "sizeof(size_t) == 4", "dgemv_", "dgesv_", "dsyev_", "dpotrf_"):
    assert token in c_probe, token
fortran_probe = (root / "test/wasm_blas_lapack_abi_smoke.f90").read_text(encoding="utf-8")
for token in ("storage_size(n)", "storage_size(0_c_size_t)", "call dgemv", "call dgesv", "call dsyev"):
    assert token in fortran_probe, token
octave_probe = (root / "test/wasm_blas_lapack_smoke.m").read_text(encoding="utf-8")
for token in ("A \\ b", "eig(S)", "chol(", " * [1; 1]"):
    assert token in octave_probe, token
print("WASM_BLAS_LAPACK_CONTRACT=pass")
