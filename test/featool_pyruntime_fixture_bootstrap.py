"""Milestone 9 deterministic companion fixture for exact-APE host qualification.

This file is never part of a production FEATool runtime.  The qualification
driver copies an already-composed runtime, replaces only the bootstrap in the
copy, and updates that copy's bootstrap hash.  The Python executable, compiled
PyRuntime payload, PYRUNTIME-BUILD.json, Tcl/Tk roots, and FEATool adapter stay
identical to the production composition.
"""

from __future__ import annotations

import importlib
import json
import os
from pathlib import Path
import struct
import sys
import time
from typing import Any


ROOT = Path(__file__).resolve().parent
PROTOCOL_STDOUT = sys.stdout.buffer
sys.stdout = sys.stderr
sys.path.insert(0, str(ROOT))

from pyruntime.companion import (  # noqa: E402
    MAX_FRAME_BYTES,
    Companion,
    read_frame,
    write_frame,
)


MODE = os.environ.get("FEATOOL_MS9_FIXTURE_MODE", "backend")


def _frame_bytes(value: Any) -> bytes:
    payload = json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    return struct.pack(">I", len(payload)) + payload


def _raw_write(data: bytes) -> None:
    PROTOCOL_STDOUT.write(data)
    PROTOCOL_STDOUT.flush()


def _read_request() -> dict[str, Any]:
    frame = read_frame(sys.stdin.buffer)
    if type(frame) is not dict:
        raise RuntimeError("fixture expected an object request")
    return frame


def _success(request_id: int, value: Any) -> None:
    write_frame(
        PROTOCOL_STDOUT,
        {"v": 1, "kind": "res", "id": request_id, "ok": True, "value": value},
    )


def _failure(request_id: int, name: str, message: str) -> None:
    write_frame(
        PROTOCOL_STDOUT,
        {
            "v": 1,
            "kind": "res",
            "id": request_id,
            "ok": False,
            "error": {"name": name, "message": message},
        },
    )


def _backend_fixture() -> None:
    """Run the real compiled companion/backend with Tk presentation stubbed."""

    import pyruntime.backend as backend
    import pyruntime.gui as gui

    uidlg_module = importlib.import_module("pyruntime.gui.uidlg")
    progress_module = importlib.import_module("pyruntime.gui.progress")
    progress_active = False

    def setup(self: Any, icon: str = "", scaling: float = 0) -> None:
        # The hosted gate qualifies protocol/ownership/callback semantics, not
        # window-system availability.  Leave the real Config object installed
        # but do not create a Tk root on a headless runner.
        self.icon = icon
        self.scaling = scaling if scaling > 0 else 1

    gui.Config.setup = setup

    def uidlg(
        name: str,
        kwargs: dict[str, Any],
        wait: bool = True,
        validate: bool = True,
        _featool_origin: bool = False,
    ) -> Any:
        del kwargs, wait, validate, _featool_origin
        import hostbridge

        if name == "ms9_callback":
            hostbridge.call(
                "pyruntime_host_callback",
                {
                    "state": {"payload": {"value": 41}},
                    "callback": "ms9_notify",
                    "record": False,
                },
                nout=0,
            )
            result, reply_error = hostbridge.call(
                "pyruntime_host_callback",
                {
                    "state": {"payload": {"value": 42}},
                    "callback": "ms9_request",
                    "record": False,
                },
                nout=2,
            )
            if reply_error:
                raise RuntimeError(f"unexpected callback reply error: {reply_error}")
            return {"callback": "done", "request_value": result}
        if name == "ms9_callback_fail":
            # "final" is rejected by the dispatcher before its handler-level
            # catch, forcing cbres ok=false and a synchronous HostCallbackError.
            hostbridge.call(
                "pyruntime_host_callback",
                {"state": {"payload": {"value": 99}}, "callback": "final"},
                nout=2,
            )
            raise AssertionError("failed callback unexpectedly returned")
        if name == "ms9_backend_fail":
            raise RuntimeError("intentional reusable backend failure")
        if name == "ms9_reuse":
            return {"reuse": True}
        if name == "ms9_modal_wait":
            # A modal operation may wait indefinitely before the next frame
            # begins.  Stay silent beyond the 30-second partial-frame deadline
            # so the host gate catches any accidental overall idle timeout.
            time.sleep(35.0)
            return {"modal": "done"}
        raise ValueError(f"unexpected fixture dialog {name!r}")

    def uidlg_fes(
        name: str,
        kwargs: dict[str, Any],
        actions: list[Any],
        *,
        validate: bool = True,
        replay_options: dict[str, Any] | None = None,
        _featool_origin: bool = False,
    ) -> Any:
        del kwargs, validate, replay_options, _featool_origin
        if name != "ms9_fes" or type(actions) is not list:
            raise RuntimeError("unexpected uidlg_fes fixture input")
        import hostbridge

        hostbridge.call(
            "pyruntime_host_callback",
            {
                "state": {"payload": {"value": 84}},
                "callback": "ms9_fes_notify",
                "record": False,
            },
            nout=0,
        )
        _, eval_error = hostbridge.call(
            "pyruntime_host_callback",
            {
                "state": {
                    "fes_replay_eval": {
                        "expression": "1+1",
                    }
                },
                "callback": "fes_replay_eval",
            },
            nout=2,
        )
        if eval_error != "Invalid FES replay host-evaluation request.":
            raise RuntimeError(f"unexpected FES eval dispatcher reply: {eval_error!r}")
        _, action_error = hostbridge.call(
            "pyruntime_host_callback",
            {
                "state": {"fes_replay_action": {}},
                "callback": "fes_replay_action",
            },
            nout=2,
        )
        if action_error != "Invalid FES replay host-action request.":
            raise RuntimeError(f"unexpected FES action dispatcher reply: {action_error!r}")
        return {
            "result": actions,
            "consumed_rows": len(actions),
            "fes_eval_error": eval_error,
            "fes_action_error": action_error,
        }

    def progress(action: str, payload: dict[str, Any]) -> Any:
        nonlocal progress_active
        del payload
        if action == "begin":
            progress_active = True
        elif action in {"update", "poll"}:
            if not progress_active:
                raise RuntimeError(f"progress {action} requires an active service")
        elif action == "end":
            progress_active = False
        else:
            raise RuntimeError(f"unexpected progress action {action!r}")
        return {"active": progress_active, "cancelled": False}

    uidlg_module.uidlg = uidlg
    uidlg_module.uidlg_fes = uidlg_fes
    progress_module.progress = progress
    Companion(sys.stdin.buffer, PROTOCOL_STDOUT, backend.run).serve()


def _codec_fixture() -> None:
    init = _read_request()
    _success(int(init["id"]), True)

    while True:
        request = _read_request()
        request_id = int(request["id"])
        args = request.get("args")
        if request.get("op") != "progress" or type(args) is not list or len(args) != 2:
            _failure(request_id, "FixtureError", "unexpected codec request")
            continue
        action, payload = args
        if action == "ping":
            _success(request_id, True)
            continue
        if action != "codec" or type(payload) is not dict:
            _failure(request_id, "FixtureError", "unexpected codec action")
            continue

        expected = {
            "numeric_empty": {"featool_bridge_type__": "num", "shape": [0, 0], "data": []},
            "cell_empty": {"featool_bridge_type__": "cell", "shape": [1, 0], "data": []},
            "row": {"featool_bridge_type__": "num", "shape": [1, 3], "data": [1.0, 2.0, 3.0]},
            "column": {
                "featool_bridge_type__": "num",
                "shape": [3, 1],
                "data": [1.0, 2.0, 3.0],
            },
            "matrix": {
                "featool_bridge_type__": "num",
                "shape": [2, 2],
                "data": [1.0, 3.0, 2.0, 4.0],
            },
            "logical_matrix": {
                "featool_bridge_type__": "log",
                "shape": [2, 2],
                "data": [True, True, False, False],
            },
            "nan_value": {"featool_bridge_type__": "num", "shape": [1, 1], "data": ["nan"]},
            "inf_value": {"featool_bridge_type__": "num", "shape": [1, 1], "data": ["+inf"]},
            "text": "café λ",
            # FEATool's direct sentinel is an ordinary struct on the host-to-
            # Python leg.  The real companion normalizes this exact object to
            # None; Python-to-host None is the tagged envelope below.
            "none_sentinel": {"featool_pydlg_none": True},
        }
        for key, value in expected.items():
            if payload.get(key) != value:
                _failure(request_id, "FixtureCodecError", f"unexpected wire value for {key}")
                break
        else:
            struct_array = payload.get("struct_array")
            zero_field = payload.get("zero_field_struct_array")
            if not (
                type(struct_array) is dict
                and struct_array.get("featool_bridge_type__") == "struct"
                and struct_array.get("shape") == [1, 2]
                and struct_array.get("fields") == ["a", "b"]
                and struct_array.get("data")
                == [{"a": 1.0, "b": "x"}, {"a": 2.0, "b": "y"}]
                and type(zero_field) is dict
                and zero_field.get("featool_bridge_type__") == "struct"
                and zero_field.get("shape") == [1, 2]
                and zero_field.get("fields") == []
                and zero_field.get("data") == [{}, {}]
            ):
                _failure(request_id, "FixtureCodecError", "unexpected struct-array wire value")
                continue

            value = {
                "numeric_empty": {"featool_bridge_type__": "num", "shape": [0, 0], "data": []},
                "cell_empty": {"featool_bridge_type__": "cell", "shape": [1, 0], "data": []},
                "row": {"featool_bridge_type__": "num", "shape": [1, 3], "data": [1.0, 2.0, 3.0]},
                "column": {
                    "featool_bridge_type__": "num",
                    "shape": [3, 1],
                    "data": [1.0, 2.0, 3.0],
                },
                "matrix": {
                    "featool_bridge_type__": "num",
                    "shape": [2, 2],
                    "data": [1.0, 3.0, 2.0, 4.0],
                },
                "logical_matrix": {
                    "featool_bridge_type__": "log",
                    "shape": [2, 2],
                    "data": [True, True, False, False],
                },
                "struct_array": {
                    "featool_bridge_type__": "struct",
                    "shape": [1, 2],
                    "fields": ["a", "b"],
                    "data": [{"a": 1.0, "b": "x"}, {"a": 2.0, "b": "y"}],
                },
                "zero_field_struct_array": {
                    "featool_bridge_type__": "struct",
                    "shape": [1, 2],
                    "fields": [],
                    "data": [{}, {}],
                },
                "text": "café λ",
                "nan_value": {"featool_bridge_type__": "num", "shape": [1, 1], "data": ["nan"]},
                "inf_value": {"featool_bridge_type__": "num", "shape": [1, 1], "data": ["+inf"]},
                "none_value": {"featool_bridge_type__": "none"},
            }
            _success(request_id, value)


def _single_raw_failure(mode: str) -> None:
    if mode == "delay":
        request = _read_request()
        request_id = int(request["id"])
        time.sleep(0.75)
        _success(request_id, True)
        # Keep serving a reusable channel after the delayed initialization.
        while True:
            followup = _read_request()
            _success(int(followup["id"]), True)
    if mode == "init-fail":
        request = _read_request()
        request_id = int(request["id"])
        _failure(request_id, "FixtureInitError", "intentional first init failure")
        time.sleep(5)
        return

    # F2 cases all reach READY first, then corrupt one active follow-up call.
    init = _read_request()
    _success(int(init["id"]), True)
    request = _read_request()
    request_id = int(request["id"])

    if mode == "child-exit":
        return
    if mode == "wrong-version":
        _raw_write(_frame_bytes({"v": 2, "kind": "res", "id": request_id, "ok": True, "value": True}))
        return
    if mode == "wrong-id":
        _raw_write(
            _frame_bytes({"v": 1, "kind": "res", "id": request_id + 1, "ok": True, "value": True})
        )
        return
    if mode == "extra-field":
        _raw_write(
            _frame_bytes(
                {"v": 1, "kind": "res", "id": request_id, "ok": True, "value": True, "future": 1}
            )
        )
        return
    if mode == "missing-field":
        _raw_write(_frame_bytes({"v": 1, "kind": "res", "id": request_id, "ok": True}))
        return
    if mode == "wrong-type":
        _raw_write(
            _frame_bytes({"v": 1, "kind": "res", "id": request_id, "ok": 1, "value": True})
        )
        return
    if mode == "invalid-callback-arity":
        _raw_write(
            _frame_bytes(
                {
                    "v": 1,
                    "kind": "cb",
                    "id": request_id,
                    "nout": 1,
                    "event": {"state": {"payload": {"value": 1}}, "callback": "ms9_notify"},
                }
            )
        )
        return
    if mode == "zero-length":
        _raw_write(struct.pack(">I", 0))
        return
    if mode == "oversized":
        _raw_write(struct.pack(">I", MAX_FRAME_BYTES + 1))
        return
    if mode == "invalid-utf8":
        _raw_write(struct.pack(">I", 1) + b"\xff")
        return
    if mode == "invalid-json":
        _raw_write(struct.pack(">I", 1) + b"{")
        return
    if mode == "partial-header":
        _raw_write(struct.pack(">I", 10)[:2])
        time.sleep(35.0)
        return
    if mode == "partial-frame":
        _raw_write(struct.pack(">I", 10) + b"{}")
        # Keep the peer alive and silent so this exercises the host's
        # 30-second partial-frame completion deadline rather than EOF.
        time.sleep(35.0)
        return
    if mode == "order-violation":
        _raw_write(
            _frame_bytes({"v": 1, "kind": "cbres", "id": request_id, "ok": True, "values": []})
        )
        return
    raise RuntimeError(f"unknown raw failure mode {mode!r}")


def _write_failure_fixture() -> None:
    init = _read_request()
    _success(int(init["id"]), True)
    # Keep the child alive while closing only its read side.  The next host
    # request must fail in the write pump, not be mistaken for idle child death.
    os.close(sys.stdin.fileno())
    time.sleep(8)


def main() -> int:
    if MODE == "backend":
        _backend_fixture()
        return 0
    if MODE == "codec":
        _codec_fixture()
        return 0
    if MODE == "write-failure":
        _write_failure_fixture()
        return 0
    if MODE in {
        "child-exit",
        "delay",
        "init-fail",
        "wrong-version",
        "wrong-id",
        "extra-field",
        "missing-field",
        "wrong-type",
        "invalid-callback-arity",
        "zero-length",
        "oversized",
        "invalid-utf8",
        "invalid-json",
        "partial-header",
        "partial-frame",
        "order-violation",
    }:
        _single_raw_failure(MODE)
        return 0
    raise RuntimeError(f"unknown FEATOOL_MS9_FIXTURE_MODE {MODE!r}")


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except BrokenPipeError:
        raise SystemExit(0)
