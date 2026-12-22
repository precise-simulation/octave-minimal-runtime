# Wasm3 extension ABI v1

## Status

ABI v1 is the first host/module compatibility contract for the independent
Wasm3 extension experiment. It is intentionally narrow and is not an Octave
`.oct` or MEX ABI. No Cosmopolitan runtime, compiler, or binary format is part
of this design.

## Module contract

Every module must export:

```wat
(func (export "abi_version") (result i32)
  i32.const 1)
```

The host resolves and calls this export during load. A missing export, wrong
signature, trap, or version other than `1` rejects the module before it is
made available to callers. Future incompatible contracts use a new integer
version; the host does not guess compatibility from the other exports.

## Typed calls

ABI v1 defines two synchronous call shapes:

| Operation | Export signature | Semantics |
| --- | --- | --- |
| Scalar | `(f64) -> f64` | One IEEE-754 binary64 value in and one out. |
| Array | `(i32 pointer, i32 count) -> ()` | In-place binary64 array transformation in linear memory 0. |

The array pointer is a byte offset in Wasm linear memory, not a native pointer.
The host places the input at offset zero and limits a call to eight elements;
therefore bytes `[0, 64)` are reserved for host array staging. A module must
not place persistent data or state in this range. A guest must not retain the
offset as a host address. The host copies input bytes into guest memory before
the call and copies results out only after the call returns successfully. It
reacquires the memory base after every guest call because `memory.grow` may
relocate the backing allocation. Guest results must be finite binary64 values.

## Ownership and lifecycle

- A successful load owns the Wasm3 environment, runtime, and module bytes.
- The destination `wasm3_module` must be zero-initialized and must not already
  own a loaded instance. Free an instance before reusing its structure.
- The runtime owns the parsed/loaded module after `m3_LoadModule` succeeds.
- Each `wasm3_module` is an isolated runtime instance; instances share no
  mutable linear memory through this host API. The native probe loads the
  primary and alternate modules simultaneously, exercises their distinct
  scalar/array behavior, and grows only the alternate instance's memory.
- Calls are synchronous. The host does not retain guest-memory pointers across
  calls and does not permit concurrent or re-entrant calls on one instance.
- `wasm3_module_free` is the terminal lifecycle operation. It releases the
  runtime, environment, and source bytes, then clears the structure. Callers
  must not use an instance after freeing it.
- The caller owns scalar/array input and output buffers. The guest owns its
  linear memory; the host only borrows it for the duration of a call.

## Host surface and resource limits

ABI v1 exposes no host functions or ambient filesystem, process, network, or
clock capabilities. Modules with any imports are rejected before Wasm3 loads
them. The current host policy is:

- Maximum module file size: 16 MiB.
- Wasm3 runtime operand/call stack allocation: 64 KiB.
- Exactly zero or one defined linear memory; if present, it must declare an
  explicit maximum of at most 256 64-KiB pages (16 MiB). Unbounded memory,
  shared/memory64 flags, imported memory, and multiple memories are rejected.
  A declared maximum of zero pages is valid and remains a zero-page maximum.
- Maximum array call length: 8 binary64 elements (64 bytes).
- Maximum interpreted instruction budget: 1,000,000 operations per host call.
- Scalar and array results must be finite.
- Guest linear memory may grow only up to its declared 16 MiB maximum; the
  host refreshes its memory pointer after a call. The probe does not yet
  enforce a wall-clock deadline or provide a stack-exhaustion recovery
  guarantee.

The instruction budget is enforced by a small, deterministic patch applied to
the pinned Wasm3 0.5.0 source during the native build. The patch routes both
ordinary and branch dispatch through `m3_Yield`, which decrements a per-thread
counter. Module initialization (including a guest start function), ABI
validation, scalar calls, and array calls run under a fresh budget. Exhaustion
aborts the guest call and returns `WASM3_STATUS_RESOURCE_LIMIT`. The
thread-local counter keeps independent runtime calls on different threads
from sharing fuel; calls on one runtime
remain non-concurrent and non-reentrant. The build verifies that the expected
interpreter dispatch hook was installed before compiling Wasm3. The pinned
Wasm3 release also has a start-function index-zero bug: it tests the start
function index as a boolean even though `-1` is the absent sentinel. The build
patches this check to `>= 0`; regression fixtures put both a trapping and an
infinite-loop start function at index zero, so both execution and metering are
exercised. Wasm3 also uses zero as an internal sentinel for an unspecified
memory maximum, so the build preserves the declared maximum directly; a
zero-maximum fixture verifies that `memory.grow` fails rather than expanding to
the runtime's default unbounded maximum. A boundary fixture grows a memory to
the full 256-page limit and verifies that one additional page cannot be grown.

The host validates scalar and array results before copying them into caller
buffers. Traps and resource exhaustion therefore leave caller-owned output
buffers unchanged. Guest traps in ABI validation, scalar calls, and array
calls have separate regression coverage.

These limits are qualification guards, not a claim that Wasm3 v0.5.0 is a
complete security sandbox for hostile modules. The instruction budget bounds
interpreter dispatch but is not a wall-clock deadline and does not provide
native stack-exhaustion recovery or process isolation. Do not load untrusted
modules in a privileged process. Before production use, add a reviewed opt-in
import capability model and determine whether wall-clock isolation requires a
separate worker process.

## Error behavior

The C wrapper returns `WASM3_STATUS_OK` on success and a negative
`wasm3_status` value on failure, with a bounded diagnostic string when the
caller supplies an error buffer. The public status categories distinguish
invalid arguments, I/O, allocation, malformed modules, module-load errors,
ABI mismatch, missing exports, signature mismatch, guest traps, memory bounds,
non-finite results, resource-limit violations, and unsupported imports. The
diagnostic text is supplementary and is not a stable machine-readable
interface.

## Compatibility and evolution

An incompatible change to call signatures, value representation, ownership,
or lifecycle requires an ABI version increment. Additive host capabilities
must remain opt-in and must not silently become ambient imports. Tests must
cover both acceptance of v1 modules and rejection of unsupported versions.
