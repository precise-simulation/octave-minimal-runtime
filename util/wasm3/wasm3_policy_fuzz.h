#ifndef WASM3_POLICY_FUZZ_H
#define WASM3_POLICY_FUZZ_H

#include "wasm3_extension_runtime.h"

/* Internal test entry point for the pre-instantiation binary policy gate. */
wasm3_status wasm3_validate_binary_policy (const uint8_t *bytes, uint32_t size,
                                           char *error_text,
                                           size_t error_capacity);

#endif
