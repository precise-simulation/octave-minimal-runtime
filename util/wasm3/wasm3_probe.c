#include "wasm3_extension_runtime.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int
main (int argc, char **argv)
{
  wasm3_module module = { 0 };
  char error_text[256] = { 0 };
  double result = 0.0;
  double values[] = { 1.0, 2.0, 3.0, 4.0 };
  double expected_add;

  if (argc == 4)
    {
      wasm3_status expected_status;
      wasm3_status status;
      if (strcmp (argv[3], "expect-abi-rejection") == 0)
        expected_status = WASM3_STATUS_ABI_MISMATCH;
      else if (strcmp (argv[3], "expect-resource-rejection") == 0)
        expected_status = WASM3_STATUS_RESOURCE_LIMIT;
      else if (strcmp (argv[3], "expect-import-rejection") == 0)
        expected_status = WASM3_STATUS_UNSUPPORTED_IMPORT;
      else if (strcmp (argv[3], "expect-malformed-rejection") == 0)
        expected_status = WASM3_STATUS_INVALID_MODULE;
      else if (strcmp (argv[3], "expect-trap-rejection") == 0)
        expected_status = WASM3_STATUS_TRAP;
      else
        {
          fprintf (stderr, "unknown rejection expectation: %s\n", argv[3]);
          return 64;
        }
      status = wasm3_module_load (&module, argv[1], error_text,
                                  sizeof (error_text));
      if (status != expected_status)
        {
          fprintf (stderr, "WASM3_REJECTION_ERROR=expected=%d status=%d error=%s\n",
                   expected_status, status, error_text);
          wasm3_module_free (&module);
          return 9;
        }
      puts ("WASM3_POLICY_REJECTION=pass");
      return 0;
    }
  if (argc != 3)
    {
      fprintf (stderr, "usage: %s MODULE.wasm EXPECTED_ADD\n", argv[0]);
      return 64;
    }
  expected_add = strtod (argv[2], NULL);
  if (wasm3_module_load (&module, argv[1], error_text, sizeof (error_text)) != 0)
    {
      fprintf (stderr, "WASM3_LOAD_ERROR=%s\n", error_text);
      return 1;
    }
  if (module.abi_version != WASM3_EXTENSION_ABI_VERSION)
    {
      fprintf (stderr, "WASM3_ABI_VERSION_ERROR=unexpected version %u\n",
               module.abi_version);
      wasm3_module_free (&module);
      return 8;
    }
  if (wasm3_call_scalar (&module, "add_one", 41.0, &result,
                         error_text, sizeof (error_text)) != 0
      || result != 41.0 + expected_add)
    {
      fprintf (stderr, "WASM3_SCALAR_ERROR=%s result=%.17g\n", error_text, result);
      wasm3_module_free (&module);
      return 2;
    }
  if (wasm3_call_scalar (&module, "identity", 4.9406564584124654e-324,
                         &result, error_text, sizeof (error_text)) != 0
      || result != 4.9406564584124654e-324)
    {
      fprintf (stderr, "WASM3_IDENTITY_ERROR=%s result=%.17g\n", error_text, result);
      wasm3_module_free (&module);
      return 3;
    }
  if (wasm3_call_array (&module, "add_one_array", values, 4,
                        error_text, sizeof (error_text)) != 0)
    {
      fprintf (stderr, "WASM3_ARRAY_ERROR=%s\n", error_text);
      wasm3_module_free (&module);
      return 4;
    }
  if (wasm3_call_scalar (&module, "add_one_array", 1.0, &result,
                         error_text, sizeof (error_text))
      != WASM3_STATUS_SIGNATURE_MISMATCH)
    {
      fprintf (stderr, "WASM3_SIGNATURE_GUARD_ERROR=wrong-signature accepted\n");
      wasm3_module_free (&module);
      return 6;
    }
  if (wasm3_call_array (&module, "add_one_array", values, 9,
                        error_text, sizeof (error_text))
      != WASM3_STATUS_INVALID_ARGUMENT)
    {
      fprintf (stderr, "WASM3_ARRAY_LIMIT_ERROR=oversized array accepted\n");
      wasm3_module_free (&module);
      return 7;
    }
  for (uint32_t i = 0; i < 4; ++i)
    if (values[i] != (double) (i + 1) + expected_add)
      {
        fprintf (stderr, "WASM3_ARRAY_MISMATCH index=%u value=%.17g\n", i, values[i]);
        wasm3_module_free (&module);
        return 5;
      }

  wasm3_module_free (&module);
  puts ("WASM3_EXTENSION_PROBE=pass");
  return 0;
}
