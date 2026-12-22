#ifndef WASM3_EXTENSION_RUNTIME_H
#define WASM3_EXTENSION_RUNTIME_H

#include <stddef.h>
#include <stdint.h>

#include "wasm3.h"

#define WASM3_EXTENSION_ABI_VERSION 1u

typedef struct
{
  IM3Environment environment;
  IM3Runtime runtime;
  IM3Module parsed_module;
  uint8_t *wasm_bytes;
  uint32_t wasm_size;
  uint32_t abi_version;
} wasm3_module;

int wasm3_module_load (wasm3_module *module, const char *path,
                       char *error_text, size_t error_capacity);
void wasm3_module_free (wasm3_module *module);
int wasm3_call_scalar (wasm3_module *module, const char *export_name,
                       double input, double *output,
                       char *error_text, size_t error_capacity);
int wasm3_call_array (wasm3_module *module, const char *export_name,
                      double *values, uint32_t count,
                      char *error_text, size_t error_capacity);

#endif
