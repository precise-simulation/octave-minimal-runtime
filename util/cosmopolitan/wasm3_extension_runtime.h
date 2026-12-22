#ifndef COSMOPOLITAN_WASM3_EXTENSION_RUNTIME_H
#define COSMOPOLITAN_WASM3_EXTENSION_RUNTIME_H

#include <stddef.h>
#include <stdint.h>

#include "wasm3.h"

typedef struct
{
  IM3Environment environment;
  IM3Runtime runtime;
  IM3Module parsed_module;
  uint8_t *wasm_bytes;
  uint32_t wasm_size;
} cosmo_wasm_module;

int cosmo_wasm_module_load (cosmo_wasm_module *module, const char *path,
                            char *error_text, size_t error_capacity);
void cosmo_wasm_module_free (cosmo_wasm_module *module);
int cosmo_wasm_call_scalar (cosmo_wasm_module *module, const char *export_name,
                            double input, double *output,
                            char *error_text, size_t error_capacity);
int cosmo_wasm_call_array (cosmo_wasm_module *module, const char *export_name,
                           double *values, uint32_t count,
                           char *error_text, size_t error_capacity);

#endif
