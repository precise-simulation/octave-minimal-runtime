#include "wasm3_extension_runtime.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define WASM3_MAX_MODULE_BYTES (16u * 1024u * 1024u)

static void
set_error (char *error_text, size_t error_capacity, const char *message)
{
  if (error_text && error_capacity)
    snprintf (error_text, error_capacity, "%s", message ? message : "unknown error");
}

void
wasm3_module_free (wasm3_module *module)
{
  if (! module)
    return;

  if (module->runtime)
    m3_FreeRuntime (module->runtime);
  if (module->parsed_module)
    m3_FreeModule (module->parsed_module);
  if (module->environment)
    m3_FreeEnvironment (module->environment);
  free (module->wasm_bytes);
  memset (module, 0, sizeof (*module));
}

wasm3_status
wasm3_module_load (wasm3_module *module, const char *path,
                   char *error_text, size_t error_capacity)
{
  FILE *file = NULL;
  long file_size;
  M3Result result;

  if (! module || ! path || ! *path)
    {
      set_error (error_text, error_capacity, "invalid WASM module arguments");
      return WASM3_STATUS_INVALID_ARGUMENT;
    }
  memset (module, 0, sizeof (*module));

  file = fopen (path, "rb");
  if (! file)
    {
      set_error (error_text, error_capacity, "could not open WASM module");
      return WASM3_STATUS_IO_ERROR;
    }
  if (fseek (file, 0, SEEK_END) != 0 || (file_size = ftell (file)) <= 0
      || (unsigned long) file_size > WASM3_MAX_MODULE_BYTES
      || fseek (file, 0, SEEK_SET) != 0)
    {
      fclose (file);
      set_error (error_text, error_capacity, "WASM module has an invalid size");
      return WASM3_STATUS_INVALID_MODULE;
    }

  module->wasm_size = (uint32_t) file_size;
  module->wasm_bytes = (uint8_t *) malloc (module->wasm_size);
  if (! module->wasm_bytes)
    {
      fclose (file);
      wasm3_module_free (module);
      set_error (error_text, error_capacity, "could not allocate WASM module bytes");
      return WASM3_STATUS_OUT_OF_MEMORY;
    }
  if (fread (module->wasm_bytes, 1, module->wasm_size, file) != module->wasm_size)
    {
      fclose (file);
      wasm3_module_free (module);
      set_error (error_text, error_capacity, "could not read complete WASM module");
      return WASM3_STATUS_IO_ERROR;
    }
  fclose (file);

  module->environment = m3_NewEnvironment ();
  if (! module->environment)
    {
      wasm3_module_free (module);
      set_error (error_text, error_capacity, "could not create Wasm3 environment");
      return WASM3_STATUS_OUT_OF_MEMORY;
    }
  module->runtime = m3_NewRuntime (module->environment, 64 * 1024, NULL);
  if (! module->runtime)
    {
      wasm3_module_free (module);
      set_error (error_text, error_capacity, "could not create Wasm3 runtime");
      return WASM3_STATUS_OUT_OF_MEMORY;
    }

  result = m3_ParseModule (module->environment, &module->parsed_module,
                           module->wasm_bytes, module->wasm_size);
  if (result)
    {
      set_error (error_text, error_capacity, result);
      wasm3_module_free (module);
      return WASM3_STATUS_INVALID_MODULE;
    }
  result = m3_LoadModule (module->runtime, module->parsed_module);
  if (result)
    {
      set_error (error_text, error_capacity, result);
      wasm3_module_free (module);
      return WASM3_STATUS_MODULE_LOAD_ERROR;
    }

  /* A successfully loaded module is owned by the runtime. */
  module->parsed_module = NULL;

  /* Every extension must explicitly declare the host ABI it implements. */
  {
    IM3Function abi_function = NULL;
    const void *abi_result[1];
    uint32_t abi_version = 0;

    result = m3_FindFunction (&abi_function, module->runtime, "abi_version");
    if (result || m3_GetArgCount (abi_function) != 0
        || m3_GetRetCount (abi_function) != 1
        || m3_GetRetType (abi_function, 0) != c_m3Type_i32)
      {
        wasm3_module_free (module);
        set_error (error_text, error_capacity,
                   "WASM module does not export the required abi_version () -> i32");
        return WASM3_STATUS_ABI_MISMATCH;
      }
    result = m3_Call (abi_function, 0, NULL);
    if (! result)
      {
        abi_result[0] = &abi_version;
        result = m3_GetResults (abi_function, 1, abi_result);
      }
    if (result || abi_version != WASM3_EXTENSION_ABI_VERSION)
      {
        wasm3_module_free (module);
        set_error (error_text, error_capacity,
                   "WASM module ABI version is unsupported (host requires version 1)");
        return WASM3_STATUS_ABI_MISMATCH;
      }
    module->abi_version = abi_version;
  }
  return 0;
}

wasm3_status
wasm3_call_scalar (wasm3_module *module, const char *export_name,
                   double input, double *output,
                   char *error_text, size_t error_capacity)
{
  IM3Function function = NULL;
  const void *arguments[1];
  const void *results[1];
  M3Result result;

  if (! module || ! module->runtime || ! export_name || ! output)
    {
      set_error (error_text, error_capacity, "invalid scalar WASM call arguments");
      return WASM3_STATUS_INVALID_ARGUMENT;
    }
  result = m3_FindFunction (&function, module->runtime, export_name);
  if (result)
    {
      set_error (error_text, error_capacity, result);
      return WASM3_STATUS_EXPORT_NOT_FOUND;
    }
  if (m3_GetArgCount (function) != 1 || m3_GetArgType (function, 0) != c_m3Type_f64
      || m3_GetRetCount (function) != 1 || m3_GetRetType (function, 0) != c_m3Type_f64)
    {
      set_error (error_text, error_capacity, "WASM scalar export has the wrong signature");
      return WASM3_STATUS_SIGNATURE_MISMATCH;
    }

  arguments[0] = &input;
  result = m3_Call (function, 1, arguments);
  if (result)
    {
      set_error (error_text, error_capacity, result);
      return WASM3_STATUS_TRAP;
    }
  results[0] = output;
  result = m3_GetResults (function, 1, results);
  if (result)
    {
      set_error (error_text, error_capacity, result);
      return WASM3_STATUS_TRAP;
    }
  if (! isfinite (*output))
    {
      set_error (error_text, error_capacity, "WASM scalar export returned a non-finite value");
      return WASM3_STATUS_NONFINITE_RESULT;
    }
  return 0;
}

wasm3_status
wasm3_call_array (wasm3_module *module, const char *export_name,
                  double *values, uint32_t count,
                  char *error_text, size_t error_capacity)
{
  IM3Function function = NULL;
  uint32_t memory_size = 0;
  uint32_t memory_offset = 0;
  uint32_t argument_count = count;
  uint8_t *memory;
  const void *arguments[2];
  M3Result result;
  size_t bytes;

  if (! module || ! module->runtime || ! export_name || ! values || ! count || count > 8)
    {
      set_error (error_text, error_capacity, "invalid array WASM call arguments");
      return WASM3_STATUS_INVALID_ARGUMENT;
    }
  result = m3_FindFunction (&function, module->runtime, export_name);
  if (result)
    {
      set_error (error_text, error_capacity, result);
      return WASM3_STATUS_EXPORT_NOT_FOUND;
    }
  if (m3_GetArgCount (function) != 2
      || m3_GetArgType (function, 0) != c_m3Type_i32
      || m3_GetArgType (function, 1) != c_m3Type_i32
      || m3_GetRetCount (function) != 0)
    {
      set_error (error_text, error_capacity, "WASM array export has the wrong signature");
      return WASM3_STATUS_SIGNATURE_MISMATCH;
    }

  bytes = (size_t) count * sizeof (double);
  memory = m3_GetMemory (module->runtime, &memory_size, 0);
  if (! memory || bytes > memory_size)
    {
      set_error (error_text, error_capacity, "WASM module memory is too small for the array");
      return WASM3_STATUS_MEMORY_BOUNDS;
    }
  memcpy (memory + memory_offset, values, bytes);
  arguments[0] = &memory_offset;
  arguments[1] = &argument_count;
  result = m3_Call (function, 2, arguments);
  if (result)
    {
      set_error (error_text, error_capacity, result);
      return WASM3_STATUS_TRAP;
    }
  /* A module may grow linear memory during the call; reacquire its base. */
  memory = m3_GetMemory (module->runtime, &memory_size, 0);
  if (! memory || bytes > memory_size)
    {
      set_error (error_text, error_capacity, "WASM array export invalidated its memory buffer");
      return WASM3_STATUS_MEMORY_BOUNDS;
    }
  memcpy (values, memory + memory_offset, bytes);
  for (uint32_t i = 0; i < count; ++i)
    if (! isfinite (values[i]))
      {
        set_error (error_text, error_capacity, "WASM array export returned a non-finite value");
          return WASM3_STATUS_NONFINITE_RESULT;
      }
  return 0;
}
