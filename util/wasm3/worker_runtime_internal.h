#ifndef WASM3_WORKER_RUNTIME_INTERNAL_H
#define WASM3_WORKER_RUNTIME_INTERNAL_H

#include "wasm3_extension_runtime.h"

wasm3_status wasm3_validate_binary_policy (const uint8_t *bytes,
                                            uint32_t size,
                                            char *error_text,
                                            size_t error_capacity);

#ifdef WASM3_WORKER_EXECUTABLE
wasm3_status wasm3_worker_module_load_bytes (wasm3_module *module,
                                              const uint8_t *bytes,
                                              uint32_t size,
                                              char *error_text,
                                              size_t error_capacity);
#endif

#endif
