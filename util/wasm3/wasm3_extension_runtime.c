#include "wasm3_extension_runtime.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define WASM3_MAX_MODULE_BYTES (16u * 1024u * 1024u)
#define WASM3_MAX_LINEAR_MEMORY_PAGES 256u

#if defined(_MSC_VER)
#  define WASM3_THREAD_LOCAL __declspec(thread)
#else
#  define WASM3_THREAD_LOCAL __thread
#endif

static WASM3_THREAD_LOCAL uint64_t wasm3_fuel_remaining;
static WASM3_THREAD_LOCAL int wasm3_fuel_active;
static WASM3_THREAD_LOCAL int wasm3_fuel_exhausted;

/* Wasm3 calls this hook once for each interpreted operation. */
M3Result
wasm3_fuel_check (void)
{
  static const char exhausted[] = "WASM3 instruction budget exhausted";
  if (! wasm3_fuel_active)
    return NULL;
  if (wasm3_fuel_remaining == 0)
    {
      wasm3_fuel_exhausted = 1;
      return exhausted;
    }
  --wasm3_fuel_remaining;
  return NULL;
}

static void
wasm3_fuel_begin (uint64_t budget)
{
  wasm3_fuel_remaining = budget;
  wasm3_fuel_exhausted = 0;
  wasm3_fuel_active = 1;
}

static int
wasm3_fuel_end (void)
{
  int exhausted = wasm3_fuel_exhausted;
  wasm3_fuel_active = 0;
  wasm3_fuel_remaining = 0;
  wasm3_fuel_exhausted = 0;
  return exhausted;
}

static void set_error (char *error_text, size_t error_capacity,
                       const char *message);

static int
is_guest_trap (M3Result result)
{
  return result && strncmp (result, "[trap]", 6) == 0;
}

static int
read_u32_leb (const uint8_t **cursor, const uint8_t *end, uint32_t *value)
{
  uint32_t result = 0;
  unsigned int shift = 0;

  for (unsigned int i = 0; i < 5; ++i)
    {
      uint8_t byte;
      if (*cursor >= end)
        return 0;
      byte = *(*cursor)++;
      if (i == 4 && (byte & 0xf0u) != 0)
        return 0;
      result |= (uint32_t) (byte & 0x7fu) << shift;
      if ((byte & 0x80u) == 0)
        {
          if (i != 0 && (byte & 0x7fu) == 0)
            return 0; /* Reject non-canonical unsigned LEB encodings. */
          *value = result;
          return 1;
        }
      shift += 7;
    }
  return 0;
}

/* Apply host policy before Wasm3 allocates guest linear memory. */
wasm3_status
wasm3_validate_binary_policy (const uint8_t *bytes, uint32_t size,
                             char *error_text, size_t error_capacity)
{
  const uint8_t *cursor;
  const uint8_t *end;
  int saw_memory_section = 0;
  uint16_t seen_sections = 0;
  uint8_t last_section_order = 0;

  if (! bytes)
    {
      set_error (error_text, error_capacity, "null WebAssembly binary buffer");
      return WASM3_STATUS_INVALID_ARGUMENT;
    }
  if (size > WASM3_MAX_MODULE_BYTES)
    {
      set_error (error_text, error_capacity, "WebAssembly binary exceeds the 16 MiB host limit");
      return WASM3_STATUS_RESOURCE_LIMIT;
    }
  if (size < 8 || memcmp (bytes, "\0asm\1\0\0\0", 8) != 0)
    {
      set_error (error_text, error_capacity, "invalid WebAssembly binary header");
      return WASM3_STATUS_INVALID_MODULE;
    }

  cursor = bytes + 8;
  end = bytes + size;
  while (cursor < end)
    {
      uint8_t section_id = *cursor++;
      uint8_t section_order;
      uint32_t section_size;
      const uint8_t *section_end;
      uint32_t count;

      if (! read_u32_leb (&cursor, end, &section_size)
          || (size_t) (end - cursor) < section_size)
        {
          set_error (error_text, error_capacity, "malformed WebAssembly section bounds");
          return WASM3_STATUS_INVALID_MODULE;
        }
      section_end = cursor + section_size;

      if (section_id > 12)
        {
          set_error (error_text, error_capacity, "unsupported WebAssembly section id");
          return WASM3_STATUS_INVALID_MODULE;
        }
      if (section_id != 0)
        {
          uint16_t section_mask = (uint16_t) (1u << section_id);
          section_order = section_id == 12 ? 10
            : section_id == 10 ? 11 : section_id == 11 ? 12 : section_id;
          if ((seen_sections & section_mask) || section_order < last_section_order)
            {
              set_error (error_text, error_capacity,
                         "duplicate or out-of-order WebAssembly section");
              return WASM3_STATUS_INVALID_MODULE;
            }
          seen_sections |= section_mask;
          last_section_order = section_order;
        }

      if (section_id == 2)
        {
          if (! read_u32_leb (&cursor, section_end, &count))
            {
              set_error (error_text, error_capacity, "malformed WebAssembly import section");
              return WASM3_STATUS_INVALID_MODULE;
            }
          if (count != 0)
            {
              set_error (error_text, error_capacity,
                         "WASM ABI v1 does not permit imported host capabilities");
              return WASM3_STATUS_UNSUPPORTED_IMPORT;
            }
          if (cursor != section_end)
            {
              set_error (error_text, error_capacity, "malformed WebAssembly import section");
              return WASM3_STATUS_INVALID_MODULE;
            }
        }
      else if (section_id == 5)
        {
          uint32_t flags;
          uint32_t initial_pages;
          uint32_t maximum_pages;
          if (saw_memory_section
              || ! read_u32_leb (&cursor, section_end, &count) || count > 1)
            {
              set_error (error_text, error_capacity,
                         "WASM ABI v1 supports at most one linear memory");
              return WASM3_STATUS_INVALID_MODULE;
            }
          saw_memory_section = 1;
          if (count == 1)
            {
              if (! read_u32_leb (&cursor, section_end, &flags))
                {
                  set_error (error_text, error_capacity, "malformed WebAssembly memory limits");
                  return WASM3_STATUS_INVALID_MODULE;
                }
              if (flags != 1u)
                {
                  set_error (error_text, error_capacity,
                             "WASM ABI v1 requires a memory with an explicit maximum");
                  return WASM3_STATUS_RESOURCE_LIMIT;
                }
              if (! read_u32_leb (&cursor, section_end, &initial_pages)
                  || ! read_u32_leb (&cursor, section_end, &maximum_pages))
                {
                  set_error (error_text, error_capacity, "malformed WebAssembly memory limits");
                  return WASM3_STATUS_INVALID_MODULE;
                }
              if (initial_pages > maximum_pages
                  || maximum_pages > WASM3_MAX_LINEAR_MEMORY_PAGES)
                {
                  set_error (error_text, error_capacity,
                             "WASM linear memory exceeds the 16 MiB host limit");
                  return WASM3_STATUS_RESOURCE_LIMIT;
                }
            }
          if (cursor != section_end)
            {
              set_error (error_text, error_capacity, "malformed WebAssembly memory section");
              return WASM3_STATUS_INVALID_MODULE;
            }
        }
      cursor = section_end;
    }
  return WASM3_STATUS_OK;
}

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

  {
    wasm3_status policy_status = wasm3_validate_binary_policy
      (module->wasm_bytes, module->wasm_size, error_text, error_capacity);
    if (policy_status != WASM3_STATUS_OK)
      {
        wasm3_module_free (module);
        return policy_status;
      }
  }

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

    wasm3_fuel_begin (WASM3_MAX_INSTRUCTIONS_PER_CALL);
    result = m3_FindFunction (&abi_function, module->runtime, "abi_version");
    if (result || m3_GetArgCount (abi_function) != 0
        || m3_GetRetCount (abi_function) != 1
        || m3_GetRetType (abi_function, 0) != c_m3Type_i32)
      {
        if (wasm3_fuel_end ())
          {
            set_error (error_text, error_capacity,
                       "WASM instruction budget exhausted during module initialization");
            wasm3_module_free (module);
            return WASM3_STATUS_RESOURCE_LIMIT;
          }
        if (is_guest_trap (result))
          {
            set_error (error_text, error_capacity, result);
            wasm3_module_free (module);
            return WASM3_STATUS_TRAP;
          }
        wasm3_module_free (module);
        set_error (error_text, error_capacity,
                   "WASM module does not export the required abi_version () -> i32");
        return WASM3_STATUS_ABI_MISMATCH;
      }
    result = m3_Call (abi_function, 0, NULL);
    if (wasm3_fuel_end ())
      {
        set_error (error_text, error_capacity, "WASM instruction budget exhausted during ABI validation");
        wasm3_module_free (module);
        return WASM3_STATUS_RESOURCE_LIMIT;
      }
    if (result)
      {
        set_error (error_text, error_capacity, result);
        wasm3_module_free (module);
        return WASM3_STATUS_TRAP;
      }
    abi_result[0] = &abi_version;
    result = m3_GetResults (abi_function, 1, abi_result);
    if (result)
      {
        set_error (error_text, error_capacity, result);
        wasm3_module_free (module);
        return WASM3_STATUS_TRAP;
      }
    if (abi_version != WASM3_EXTENSION_ABI_VERSION)
      {
        wasm3_module_free (module);
        set_error (error_text, error_capacity,
                   "WASM module ABI version is unsupported (host requires version 1)");
        return WASM3_STATUS_ABI_MISMATCH;
      }
    module->abi_version = abi_version;
  }
  return WASM3_STATUS_OK;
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
  double guest_output;

  if (! module || ! module->runtime || ! export_name || ! output)
    {
      set_error (error_text, error_capacity, "invalid scalar WASM call arguments");
      return WASM3_STATUS_INVALID_ARGUMENT;
    }
  wasm3_fuel_begin (WASM3_MAX_INSTRUCTIONS_PER_CALL);
  result = m3_FindFunction (&function, module->runtime, export_name);
  if (result)
    {
      if (wasm3_fuel_end ())
        {
          set_error (error_text, error_capacity, "WASM instruction budget exhausted during export resolution");
          return WASM3_STATUS_RESOURCE_LIMIT;
        }
      if (is_guest_trap (result))
        {
          set_error (error_text, error_capacity, result);
          return WASM3_STATUS_TRAP;
        }
      set_error (error_text, error_capacity, result);
      return WASM3_STATUS_EXPORT_NOT_FOUND;
    }
  if (m3_GetArgCount (function) != 1 || m3_GetArgType (function, 0) != c_m3Type_f64
      || m3_GetRetCount (function) != 1 || m3_GetRetType (function, 0) != c_m3Type_f64)
    {
      wasm3_fuel_end ();
      set_error (error_text, error_capacity, "WASM scalar export has the wrong signature");
      return WASM3_STATUS_SIGNATURE_MISMATCH;
    }

  arguments[0] = &input;
  result = m3_Call (function, 1, arguments);
  if (wasm3_fuel_end ())
    {
      set_error (error_text, error_capacity, "WASM instruction budget exhausted");
      return WASM3_STATUS_RESOURCE_LIMIT;
    }
  if (result)
    {
      set_error (error_text, error_capacity, result);
      return WASM3_STATUS_TRAP;
    }
  results[0] = &guest_output;
  result = m3_GetResults (function, 1, results);
  if (result)
    {
      set_error (error_text, error_capacity, result);
      return WASM3_STATUS_TRAP;
    }
  if (! isfinite (guest_output))
    {
      set_error (error_text, error_capacity, "WASM scalar export returned a non-finite value");
      return WASM3_STATUS_NONFINITE_RESULT;
    }
  *output = guest_output;
  return WASM3_STATUS_OK;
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
  wasm3_fuel_begin (WASM3_MAX_INSTRUCTIONS_PER_CALL);
  result = m3_FindFunction (&function, module->runtime, export_name);
  if (result)
    {
      if (wasm3_fuel_end ())
        {
          set_error (error_text, error_capacity, "WASM instruction budget exhausted during export resolution");
          return WASM3_STATUS_RESOURCE_LIMIT;
        }
      if (is_guest_trap (result))
        {
          set_error (error_text, error_capacity, result);
          return WASM3_STATUS_TRAP;
        }
      set_error (error_text, error_capacity, result);
      return WASM3_STATUS_EXPORT_NOT_FOUND;
    }
  if (m3_GetArgCount (function) != 2
      || m3_GetArgType (function, 0) != c_m3Type_i32
      || m3_GetArgType (function, 1) != c_m3Type_i32
      || m3_GetRetCount (function) != 0)
    {
      wasm3_fuel_end ();
      set_error (error_text, error_capacity, "WASM array export has the wrong signature");
      return WASM3_STATUS_SIGNATURE_MISMATCH;
    }

  bytes = (size_t) count * sizeof (double);
  memory = m3_GetMemory (module->runtime, &memory_size, 0);
  if (! memory || bytes > memory_size)
    {
      wasm3_fuel_end ();
      set_error (error_text, error_capacity, "WASM module memory is too small for the array");
      return WASM3_STATUS_MEMORY_BOUNDS;
    }
  memcpy (memory + memory_offset, values, bytes);
  arguments[0] = &memory_offset;
  arguments[1] = &argument_count;
  result = m3_Call (function, 2, arguments);
  if (wasm3_fuel_end ())
    {
      set_error (error_text, error_capacity, "WASM instruction budget exhausted");
      return WASM3_STATUS_RESOURCE_LIMIT;
    }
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
  for (uint32_t i = 0; i < count; ++i)
    {
      double guest_value;
      memcpy (&guest_value, memory + memory_offset + i * sizeof (double),
              sizeof (guest_value));
      if (! isfinite (guest_value))
        {
          set_error (error_text, error_capacity, "WASM array export returned a non-finite value");
          return WASM3_STATUS_NONFINITE_RESULT;
        }
    }
  memcpy (values, memory + memory_offset, bytes);
  return WASM3_STATUS_OK;
}
