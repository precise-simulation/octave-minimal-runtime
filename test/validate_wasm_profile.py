#!/usr/bin/env python3
"""Validate the experimental WASM feature profile."""
import json
from pathlib import Path

root = Path(__file__).resolve().parents[1]
profile = json.loads((root / "profiles/wasm-core.json").read_text(encoding="utf-8"))
assert profile["schema_version"] == 1
assert profile["target"] == "wasm32-unknown-emscripten"
assert profile["status"] == "experimental-profile-only"
assert {"interpreter", "dense-linear-algebra", "sparse-linear-algebra", "fft", "mat-v5-io"} <= set(profile["required_capabilities"])
assert {"graphics", "java", "native-mex", "package-manager"} <= set(profile["deferred_capabilities"])
assert profile["numerical_backend"]["blas"] == "netlib-reference-3.12.1-pending-wasm32-abi-qualification"
assert profile["numerical_backend"]["lapack"] == "netlib-reference-3.12.1-pending-wasm32-abi-qualification"
assert {"blas", "lapack", "pcre2", "zlib", "suitesparse", "rapidjson"} <= set(profile["required_build_dependencies"])
assert "hdf5" in profile["optional_build_dependencies"]
print("WASM_PROFILE_CONTRACT=pass")

assert profile["octave_source"]["version"] == "11.3.0"
assert profile["octave_source"]["sha256"] == "2b80f3149b2de6d1f4f2fcb4fe6515a17eb363b52111bf57b90f37bf6f5e12e1"
