#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#  define _POSIX_C_SOURCE 200809L
#endif

#include "wasm3_extension_runtime.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int
set_worker_path (const char *path)
{
#if defined(_WIN32)
  return _putenv_s ("WASM3_WORKER_PATH", path) == 0;
#else
  return setenv ("WASM3_WORKER_PATH", path, 1) == 0;
#endif
}

static void
make_stub_path (char *output, size_t capacity, const char *directory,
                const char *mode)
{
#if defined(_WIN32)
  snprintf (output, capacity, "%s\\wasm3-worker-stub-%s.exe", directory, mode);
#else
  snprintf (output, capacity, "%s/wasm3-worker-stub-%s", directory, mode);
#endif
}

static int
expect_failure (const char *module_path, const char *stub_directory,
                const char *mode, wasm3_status expected)
{
  wasm3_module module = { 0 };
  char worker_path[2048];
  char error_text[256] = { 0 };
  double output = 123.0;
  wasm3_status status;
  make_stub_path (worker_path, sizeof (worker_path), stub_directory, mode);
  if (!set_worker_path (worker_path)
      || wasm3_module_load (&module, module_path, error_text,
                            sizeof (error_text)) != WASM3_STATUS_OK)
    {
      fprintf (stderr, "worker failure fixture load failed (%s): %s\n",
               mode, error_text);
      wasm3_module_free (&module);
      return 0;
    }
  status = wasm3_call_scalar (&module, "add_one", 41.0, &output,
                              error_text, sizeof (error_text));
  if (status != expected || output != 123.0
      || wasm3_call_scalar (&module, "add_one", 41.0, &output,
                            error_text, sizeof (error_text)) != WASM3_STATUS_IO_ERROR
      || output != 123.0)
    {
      fprintf (stderr, "worker failure mismatch (%s): status=%d output=%.17g error=%s\n",
               mode, status, output, error_text);
      wasm3_module_free (&module);
      return 0;
    }
  wasm3_module_free (&module);
  return 1;
}

static int
expect_worker_diagnostic (const char *module_path, const char *stub_directory)
{
  wasm3_module module = { 0 };
  char worker_path[2048];
  char error_text[256] = { 0 };
  double output = 123.0;
  make_stub_path (worker_path, sizeof (worker_path), stub_directory, "call-error");
  if (!set_worker_path (worker_path)
      || wasm3_module_load (&module, module_path, error_text,
                            sizeof (error_text)) != WASM3_STATUS_OK
      || wasm3_call_scalar (&module, "add_one", 41.0, &output,
                            error_text, sizeof (error_text)) != WASM3_STATUS_TRAP
      || output != 123.0 || strcmp (error_text, "stub trap diagnostic") != 0)
    {
      fprintf (stderr, "worker diagnostic forwarding failed: %s\n", error_text);
      wasm3_module_free (&module);
      return 0;
    }
  wasm3_module_free (&module);
  return 1;
}

int
main (int argc, char **argv)
{
  wasm3_module module = { 0 };
  char worker_path[2048];
  char error_text[256] = { 0 };
  double scalar = 0.0;
  double values[4] = { 1.0, 2.0, 3.0, 4.0 };
  if (argc != 3)
    return 64;

  make_stub_path (worker_path, sizeof (worker_path), argv[2], "normal");
  if (!set_worker_path (worker_path)
      || wasm3_module_load (&module, argv[1], error_text,
                            sizeof (error_text)) != WASM3_STATUS_OK
      || wasm3_call_scalar (&module, "add_one", 41.0, &scalar,
                            error_text, sizeof (error_text)) != WASM3_STATUS_OK
      || scalar != 42.0
      || wasm3_call_array (&module, "add_one_array", values, 4,
                           error_text, sizeof (error_text)) != WASM3_STATUS_OK
      || values[0] != 2.0 || values[1] != 3.0
      || values[2] != 4.0 || values[3] != 5.0)
    {
      fprintf (stderr, "fake worker success path failed: %s\n", error_text);
      wasm3_module_free (&module);
      return 1;
    }
  wasm3_module_free (&module);
  if (module.environment || module.runtime || module.abi_version)
    return 2;

  if (!expect_failure (argv[1], argv[2], "stall", WASM3_STATUS_RESOURCE_LIMIT)
      || !expect_failure (argv[1], argv[2], "crash", WASM3_STATUS_IO_ERROR)
      || !expect_failure (argv[1], argv[2], "malformed", WASM3_STATUS_IO_ERROR)
      || !expect_failure (argv[1], argv[2], "truncated", WASM3_STATUS_IO_ERROR)
      || !expect_worker_diagnostic (argv[1], argv[2]))
    return 3;

  make_stub_path (worker_path, sizeof (worker_path), argv[2], "startup-stall");
  if (!set_worker_path (worker_path)
      || wasm3_module_load (&module, argv[1], error_text,
                            sizeof (error_text)) != WASM3_STATUS_RESOURCE_LIMIT
      || module.environment || module.runtime || module.abi_version)
    {
      fprintf (stderr, "worker startup deadline cleanup failed: %s\n", error_text);
      wasm3_module_free (&module);
      return 4;
    }

  make_stub_path (worker_path, sizeof (worker_path), argv[2], "missing-worker");
  if (!set_worker_path (worker_path)
      || wasm3_module_load (&module, argv[1], error_text,
                            sizeof (error_text)) != WASM3_STATUS_IO_ERROR
      || module.environment || module.runtime || module.abi_version)
    {
      fprintf (stderr, "worker startup failure cleanup failed: %s\n", error_text);
      wasm3_module_free (&module);
      return 5;
    }

  make_stub_path (worker_path, sizeof (worker_path), argv[2], "init-fail");
  if (!set_worker_path (worker_path)
      || wasm3_module_load (&module, argv[1], error_text,
                            sizeof (error_text)) != WASM3_STATUS_INVALID_MODULE
      || module.environment || module.runtime || module.abi_version
      || strcmp (error_text, "stub initialization failed") != 0)
    {
      fprintf (stderr, "worker initialization failure cleanup failed: %s\n",
               error_text);
      wasm3_module_free (&module);
      return 6;
    }
  puts ("WASM3_WORKER_FAILURE_TESTS=pass");
  return 0;
}
