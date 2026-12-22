#ifndef WASM3_EXTENSION_RUNTIME_H
#define WASM3_EXTENSION_RUNTIME_H

#include <stddef.h>
#include <stdint.h>

#include "wasm3.h"

#define WASM3_EXTENSION_ABI_VERSION 1u
#define WASM3_MAX_INSTRUCTIONS_PER_CALL UINT64_C(1000000)

typedef enum
{
  WASM3_STATUS_OK = 0,
  WASM3_STATUS_INVALID_ARGUMENT = -1,
  WASM3_STATUS_IO_ERROR = -2,
  WASM3_STATUS_OUT_OF_MEMORY = -3,
  WASM3_STATUS_INVALID_MODULE = -4,
  WASM3_STATUS_MODULE_LOAD_ERROR = -5,
  WASM3_STATUS_ABI_MISMATCH = -6,
  WASM3_STATUS_EXPORT_NOT_FOUND = -7,
  WASM3_STATUS_SIGNATURE_MISMATCH = -8,
  WASM3_STATUS_TRAP = -9,
  WASM3_STATUS_MEMORY_BOUNDS = -10,
  WASM3_STATUS_NONFINITE_RESULT = -11,
  WASM3_STATUS_RESOURCE_LIMIT = -12,
  WASM3_STATUS_UNSUPPORTED_IMPORT = -13
} wasm3_status;

typedef struct
{
  /* Opaque ownership slots; callers must not inspect these implementation fields. */
  IM3Environment environment;
  IM3Runtime runtime;
  IM3Module parsed_module;
  uint8_t *wasm_bytes;
  uint32_t wasm_size;
  uint32_t abi_version;
} wasm3_module;

wasm3_status wasm3_module_load (wasm3_module *module, const char *path,
                                char *error_text, size_t error_capacity);
void wasm3_module_free (wasm3_module *module);
wasm3_status wasm3_call_scalar (wasm3_module *module, const char *export_name,
                                double input, double *output,
                                char *error_text, size_t error_capacity);
/* ABI v1 reserves guest linear-memory bytes [0, 64) for array staging. */
wasm3_status wasm3_call_array (wasm3_module *module, const char *export_name,
                               double *values, uint32_t count,
                               char *error_text, size_t error_capacity);

#endif
