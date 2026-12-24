# Wasm3 isolated worker protocol

## Status and scope

This document specifies protocol version 1 for a persistent worker owned by one
`wasm3_module` handle. It preserves the public ABI v1 call signatures and the
existing status values. The protocol is an internal host/worker contract; it
does not add guest imports or expose host capabilities. The worker owns the
Wasm3 environment, runtime, module bytes, and instance for its entire lifetime.

The protocol is carried over one private, full-duplex local IPC stream. The
stream is binary only. Error responses may carry a bounded UTF-8 diagnostic as
specified below; other worker diagnostics go to standard error where the
platform provides it and are never parsed as protocol data. The parent starts
the worker with an explicit executable path and passes the IPC endpoint using
platform-native process arguments or inherited-handle metadata; no shell is
involved. Module bytes are read into a bounded parent-owned buffer and sent over
IPC, so the worker never reopens a caller-controlled module path.

The C host obtains the explicit worker executable path from
`WASM3_WORKER_PATH`. The value must be an absolute native path. The parent
reads and validates the complete module file before starting a worker, then
transfers those exact bytes; the worker repeats binary policy validation before
parsing or instantiating them. The worker receives a minimal environment and
closes inherited file descriptors other than its IPC channel and diagnostic
standard error.

## Wire representation

All integers are unsigned or two's-complement signed values as specified,
encoded most-significant byte first (network byte order). No C structure is
written directly to the stream. Every frame begins with this 24-byte header:

| Offset | Width | Field | Request value / validation |
| ---: | ---: | --- | --- |
| 0 | 4 | Magic | ASCII `W3WK` (`0x5733574b`) |
| 4 | 2 | Protocol version | `1`; all other versions are rejected |
| 6 | 2 | Operation | One of `1` initialize, `2` scalar, `3` array, `4` shutdown |
| 8 | 8 | Request identifier | Nonzero, strictly increasing for the worker lifetime |
| 16 | 4 | Payload length | Exact operation-specific length, at most 16 MiB + 256 bytes |
| 20 | 4 | Status | Zero in requests; a defined `wasm3_status` in responses |

Responses echo the operation and request identifier. A response header must
match the outstanding request, use a known status (`0` or one of the defined
negative ABI v1 status values), and have the exact response payload size for
that operation and status. Successful scalar responses contain exactly one
binary64 value; successful array responses contain exactly the requested count
of binary64 values. Error responses may contain a UTF-8 diagnostic of at most
255 bytes; an empty diagnostic is valid. Unknown status values, nonzero
request status, reserved operations, mismatched identifiers, and trailing or
missing payload bytes are protocol failures. A protocol failure makes the
handle unusable.

The initialize request payload is a 4-byte module byte count followed by that
many WebAssembly bytes. The count must be nonzero, at most 16 MiB, and equal to
the remaining payload length. Its successful response has an empty payload.

The scalar request payload is a 2-byte export-name byte count, the UTF-8 export
name bytes (1 through 255 bytes, no NUL), and one IEEE-754 binary64 value. The
response payload is exactly one binary64 value on success and a bounded UTF-8
diagnostic (or empty payload) on error.

The array request payload is a 2-byte export-name byte count, the UTF-8 export
name bytes (1 through 255 bytes, no NUL), a 2-byte element count (1 through 8),
and exactly `count` binary64 values. The response payload is exactly `count`
binary64 values on success and a bounded UTF-8 diagnostic (or empty payload) on
error. ABI v1's array staging region remains guest memory bytes `[0, 64)`.

Binary64 values are encoded as the 64-bit IEEE-754 interchange bit pattern in
big-endian byte order. The sender and receiver copy the bit pattern through a
`uint64_t`; they do not numerically convert it. This preserves signed zero and
subnormal values. The worker applies the existing ABI policy and rejects
non-finite guest results before responding.

The shutdown request has an empty payload. A successful response has an empty
payload, after which the worker exits with status zero. Shutdown is best effort
when the worker has already exited or the IPC stream is broken.

## State machine

The parent handle moves through `EMPTY -> STARTING -> READY -> STOPPING -> DEAD`.
Any startup, deadline, I/O, child-exit, malformed-frame, or invalid-response
failure moves it to `DEAD`. Calls are accepted only in `READY`. A failed handle
cannot be restarted or called again; the caller must free it and load a new
instance. Free is idempotent for an empty or already-dead handle.

The worker moves through `AWAIT_INIT -> READY -> EXIT`. It accepts exactly one
initialize request first. A successful initialization moves it to `READY`;
an initialization error is returned and the worker exits. In `READY`, it
accepts scalar, array, or shutdown requests in request-id order. Any malformed
frame or unrecoverable IPC error moves it to `EXIT`. A guest trap or ordinary
ABI call error is returned as a normal status and does not corrupt the protocol
state. A worker crash or forced termination is observed by the parent as
process failure or broken IPC.

## I/O, deadlines, and failure mapping

Reads and writes must loop until the complete requested byte count is
transferred, retry interrupted system calls, and treat EOF before completion as
a broken protocol. The parent uses a monotonic clock and a bounded poll/wait
loop for startup and every request. The deadline covers sending the complete
request and receiving the complete response. On expiry, the parent terminates
the worker, waits for/reaps it, closes IPC, and marks the handle dead. A worker
cannot extend its own deadline. The default deadline is 5 seconds for startup,
including IPC connection and module initialization, and 1 second per execution
request.

Worker-reported ABI statuses are preserved. Failure to start, broken IPC,
unexpected exit, timeout, or malformed protocol response maps to
`WASM3_STATUS_IO_ERROR` (or `WASM3_STATUS_RESOURCE_LIMIT` for a deadline) and
permanently invalidates the handle. Caller output buffers are changed only
after a complete, valid success response. Diagnostic text is bounded and
supplementary; callers should rely on the status field and must not parse the
diagnostic text as a machine interface.

## Resource containment and platform policy

On POSIX, the implementation uses `socketpair`, `posix_spawn`,
`poll`, `clock_gettime(CLOCK_MONOTONIC)`, `waitpid`, and child-only resource
limits. The worker applies a 128 MiB address-space limit on Linux, plus CPU and
stack limits, before module processing. Darwin does not provide a usable
`setrlimit` process-memory cap: `RLIMIT_DATA` is rejected and `RLIMIT_AS` aliases
`RLIMIT_RSS`, so macOS workers receive CPU and stack limits only. Guest linear
memory remains capped at 16 MiB. The parent owns the hard wall-clock
deadline and kills and reaps the worker process group on timeout or protocol
failure. The worker is one process per module instance; no shell or mutable
module path is involved.

On Windows, the implementation uses native `CreateProcess` with an explicit
application path, a private local named pipe, and a Job Object configured with
kill-on-close, one active process, a 128 MiB process-memory limit, and a 10
second process CPU-time limit. The worker executable reserves an 8 MiB native
stack. Parent pipe operations use overlapped I/O with monotonic deadlines. The
worker is a native Windows process even when the development build is driven by
MSYS2; qualification requires the Windows CI job to execute the native PE
worker and its Job Object tests.

Process isolation is not a complete operating-system sandbox. The worker
inherits the launching user's privileges and may retain access to inherited
handles, environment, filesystem, and other OS resources unless the launcher
explicitly restricts them. Resource limits and child-process containment vary
by platform. No claim is made that this design neutralizes Wasm3 native bugs or
all denial-of-service conditions.

## Compatibility policy

Protocol version and extension ABI version are independent. Protocol version 1
transports extension ABI v1 without changing its export signatures, memory
staging rules, or status values. A peer with an unsupported protocol version
is rejected before operation processing. Any incompatible wire-layout,
operation, or binary-value change requires a protocol version increment. Any
incompatible guest-facing change requires an extension ABI version increment.
