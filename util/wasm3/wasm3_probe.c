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
  double values[] = { 1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0 };
  double expected_add;

  if (argc == 4 && strcmp (argv[3], "expect-independent-instances") == 0)
    {
      wasm3_module primary = { 0 };
      wasm3_module alternate = { 0 };
      double primary_scalar = 0.0;
      double alternate_scalar = 0.0;
      double primary_values[] = { 1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0 };
      double alternate_values[] = { 1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0 };
      int failed = 0;

      if (wasm3_module_load (&primary, argv[1], error_text,
                             sizeof (error_text)) != WASM3_STATUS_OK
          || wasm3_module_load (&alternate, argv[2], error_text,
                                sizeof (error_text)) != WASM3_STATUS_OK)
        {
          fprintf (stderr, "WASM3_INDEPENDENT_LOAD_ERROR=%s\n", error_text);
          wasm3_module_free (&alternate);
          wasm3_module_free (&primary);
          return 20;
        }
      if (wasm3_call_scalar (&primary, "add_one", 10.0, &primary_scalar,
                             error_text, sizeof (error_text)) != WASM3_STATUS_OK
          || wasm3_call_scalar (&alternate, "add_one", 10.0, &alternate_scalar,
                                error_text, sizeof (error_text)) != WASM3_STATUS_OK
          || primary_scalar != 11.0 || alternate_scalar != 12.0)
        failed = 1;
      if (wasm3_call_array (&primary, "add_one_array", primary_values, 8,
                            error_text, sizeof (error_text)) != WASM3_STATUS_OK
          || wasm3_call_array (&alternate, "add_one_array", alternate_values, 8,
                               error_text, sizeof (error_text)) != WASM3_STATUS_OK)
        failed = 1;
      for (uint32_t i = 0; i < 8; ++i)
        if (primary_values[i] != (double) (i + 2)
            || alternate_values[i] != (double) (i + 3))
          failed = 1;
      wasm3_module_free (&primary);
      if (wasm3_call_scalar (&alternate, "add_one", 10.0, &alternate_scalar,
                             error_text, sizeof (error_text)) != WASM3_STATUS_OK
          || alternate_scalar != 12.0)
        failed = 1;
      wasm3_module_free (&alternate);
      if (failed)
        {
          fprintf (stderr, "WASM3_INDEPENDENT_INSTANCE_ERROR=%s\n", error_text);
          return 21;
        }
      puts ("WASM3_INDEPENDENT_INSTANCES=pass");
      return 0;
    }

  if (argc == 4 && strcmp (argv[3], "expect-lifecycle-stress") == 0)
    {
      for (uint32_t iteration = 0; iteration < 128; ++iteration)
        {
          wasm3_module stress_module = { 0 };
          double scalar_output = 0.0;
          double array_values[] = { 1.0, 2.0, 3.0, 4.0,
                                    5.0, 6.0, 7.0, 8.0 };
          if (wasm3_module_load (&stress_module, argv[1], error_text,
                                 sizeof (error_text)) != WASM3_STATUS_OK
              || wasm3_call_scalar (&stress_module, "add_one", 41.0,
                                    &scalar_output, error_text,
                                    sizeof (error_text)) != WASM3_STATUS_OK
              || scalar_output != 42.0
              || wasm3_call_array (&stress_module, "add_one_array",
                                   array_values, 8, error_text,
                                   sizeof (error_text)) != WASM3_STATUS_OK)
            {
              fprintf (stderr,
                       "WASM3_LIFECYCLE_STRESS_ERROR=iteration=%u error=%s\n",
                       iteration, error_text);
              wasm3_module_free (&stress_module);
              return 22;
            }
          for (uint32_t i = 0; i < 8; ++i)
            if (array_values[i] != (double) (i + 2))
              {
                fprintf (stderr,
                         "WASM3_LIFECYCLE_STRESS_ARRAY_ERROR=iteration=%u index=%u\n",
                         iteration, i);
                wasm3_module_free (&stress_module);
                return 23;
              }
          wasm3_module_free (&stress_module);
          if (stress_module.environment || stress_module.runtime
              || stress_module.parsed_module || stress_module.wasm_bytes
              || stress_module.wasm_size || stress_module.abi_version
              || wasm3_call_scalar (&stress_module, "add_one", 1.0,
                                    &scalar_output, error_text,
                                    sizeof (error_text))
                 != WASM3_STATUS_INVALID_ARGUMENT
              || scalar_output != 42.0)
            {
              fprintf (stderr,
                       "WASM3_LIFECYCLE_STRESS_CLEANUP_ERROR=iteration=%u\n",
                       iteration);
              return 24;
            }
        }
      puts ("WASM3_LIFECYCLE_STRESS=pass cycles=128");
      return 0;
    }

  if (argc == 4)
    {
      wasm3_status expected_status;
      wasm3_status status;
      if (strcmp (argv[3], "expect-scalar-trap") == 0
          || strcmp (argv[3], "expect-array-trap") == 0
          || strcmp (argv[3], "expect-fuel-exhaustion") == 0
          || strcmp (argv[3], "expect-nonfinite-results") == 0)
        {
          int array_call = strcmp (argv[3], "expect-array-trap") == 0;
          int fuel_call = strcmp (argv[3], "expect-fuel-exhaustion") == 0;
          int nonfinite_call = strcmp (argv[3], "expect-nonfinite-results") == 0;
          double scalar_output = 123.0;
          if (wasm3_module_load (&module, argv[1], error_text,
                                 sizeof (error_text)) != WASM3_STATUS_OK)
            {
              fprintf (stderr, "WASM3_TRAP_FIXTURE_LOAD_ERROR=%s\n", error_text);
              return 10;
            }
          if (nonfinite_call)
            {
              status = wasm3_call_scalar (&module, "add_one", 1.0, &scalar_output,
                                          error_text, sizeof (error_text));
              if (status != WASM3_STATUS_NONFINITE_RESULT || scalar_output != 123.0)
                {
                  fprintf (stderr, "WASM3_NONFINITE_SCALAR_ERROR=status=%d output=%.17g\n",
                           status, scalar_output);
                  wasm3_module_free (&module);
                  return 12;
                }
              status = wasm3_call_array (&module, "add_one_array", values, 4,
                                         error_text, sizeof (error_text));
            }
          else
            status = array_call
              ? wasm3_call_array (&module, "add_one_array", values, 4,
                                  error_text, sizeof (error_text))
              : wasm3_call_scalar (&module, "add_one", 1.0, &scalar_output,
                                   error_text, sizeof (error_text));
          if (status != (fuel_call ? WASM3_STATUS_RESOURCE_LIMIT
                         : nonfinite_call ? WASM3_STATUS_NONFINITE_RESULT
                         : WASM3_STATUS_TRAP)
              || (! array_call && ! nonfinite_call && scalar_output != 123.0)
              || ((array_call || nonfinite_call)
                  && (values[0] != 1.0 || values[1] != 2.0
                      || values[2] != 3.0 || values[3] != 4.0
                      || values[4] != 5.0 || values[5] != 6.0
                      || values[6] != 7.0 || values[7] != 8.0)))
            {
              fprintf (stderr, "WASM3_CALL_TRAP_ERROR=status=%d output=%.17g error=%s\n",
                       status, scalar_output, error_text);
              wasm3_module_free (&module);
              return 11;
            }
          wasm3_module_free (&module);
          puts (fuel_call ? "WASM3_FUEL_EXHAUSTION=pass"
                 : nonfinite_call ? "WASM3_NONFINITE_RESULTS=pass"
                 : "WASM3_CALL_TRAP=pass");
          return 0;
        }
      if (strcmp (argv[3], "expect-zero-max-memory") == 0)
        {
          double value = 17.0;
          if (wasm3_module_load (&module, argv[1], error_text,
                                 sizeof (error_text)) != WASM3_STATUS_OK)
            {
              fprintf (stderr, "WASM3_ZERO_MAX_MEMORY_LOAD_ERROR=%s\n", error_text);
              return 13;
            }
          status = wasm3_call_array (&module, "add_one_array", &value, 1,
                                     error_text, sizeof (error_text));
          if (status != WASM3_STATUS_MEMORY_BOUNDS || value != 17.0)
            {
              fprintf (stderr, "WASM3_ZERO_MAX_MEMORY_ERROR=status=%d value=%.17g error=%s\n",
                       status, value, error_text);
              wasm3_module_free (&module);
              return 14;
            }
          wasm3_module_free (&module);
          puts ("WASM3_ZERO_MAX_MEMORY=pass");
          return 0;
        }
      if (strcmp (argv[3], "expect-max-memory-boundary") == 0)
        {
          double value = 17.0;
          if (wasm3_module_load (&module, argv[1], error_text,
                                 sizeof (error_text)) != WASM3_STATUS_OK)
            {
              fprintf (stderr, "WASM3_MAX_MEMORY_BOUNDARY_LOAD_ERROR=%s\n", error_text);
              return 15;
            }
          status = wasm3_call_array (&module, "add_one_array", &value, 1,
                                     error_text, sizeof (error_text));
          if (status != WASM3_STATUS_OK || value != 17.0)
            {
              fprintf (stderr, "WASM3_MAX_MEMORY_BOUNDARY_ERROR=status=%d value=%.17g error=%s\n",
                       status, value, error_text);
              wasm3_module_free (&module);
              return 16;
            }
          wasm3_module_free (&module);
          puts ("WASM3_MAX_MEMORY_BOUNDARY=pass");
          return 0;
        }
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
      else if (strcmp (argv[3], "expect-fuel-rejection") == 0)
        expected_status = WASM3_STATUS_RESOURCE_LIMIT;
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
  {
    double untouched_scalar = 123.0;
    double untouched_array[8];
    memcpy (untouched_array, values, sizeof (values));
    if (wasm3_call_scalar (&module, "missing_scalar_export", 1.0,
                           &untouched_scalar, error_text, sizeof (error_text))
        != WASM3_STATUS_EXPORT_NOT_FOUND || untouched_scalar != 123.0)
      {
        fprintf (stderr, "WASM3_MISSING_SCALAR_EXPORT_ERROR=status/output mismatch\n");
        wasm3_module_free (&module);
        return 17;
      }
    if (wasm3_call_array (&module, "missing_array_export", untouched_array, 8,
                          error_text, sizeof (error_text))
        != WASM3_STATUS_EXPORT_NOT_FOUND
        || memcmp (untouched_array, values, sizeof (values)) != 0)
      {
        fprintf (stderr, "WASM3_MISSING_ARRAY_EXPORT_ERROR=status/output mismatch\n");
        wasm3_module_free (&module);
        return 18;
      }
    if (wasm3_call_scalar (&module, NULL, 1.0, &untouched_scalar,
                           error_text, sizeof (error_text))
        != WASM3_STATUS_INVALID_ARGUMENT
        || wasm3_call_array (&module, "add_one_array", values, 0,
                             error_text, sizeof (error_text))
        != WASM3_STATUS_INVALID_ARGUMENT
        || wasm3_module_load (NULL, argv[1], error_text, sizeof (error_text))
        != WASM3_STATUS_INVALID_ARGUMENT)
      {
        fprintf (stderr, "WASM3_INVALID_ARGUMENT_ERROR=status mismatch\n");
        wasm3_module_free (&module);
        return 19;
      }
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
  if (wasm3_call_array (&module, "add_one_array", values, 8,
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
  for (uint32_t i = 0; i < 8; ++i)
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
