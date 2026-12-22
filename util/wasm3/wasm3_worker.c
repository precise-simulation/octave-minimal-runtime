#if defined(__linux__) && !defined(_GNU_SOURCE)
#  define _GNU_SOURCE
#endif
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#  define _DARWIN_C_SOURCE
#endif

#include "worker_protocol.h"
#include "worker_runtime_internal.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#  ifndef _WIN32_WINNT
#    define _WIN32_WINNT 0x0601
#  endif
#  define WIN32_LEAN_AND_MEAN
#  include <windows.h>
static HANDLE worker_pipe = INVALID_HANDLE_VALUE;
#else
#  include <errno.h>
#  include <limits.h>
#  include <sys/resource.h>
#  if defined(__linux__)
#    include <sys/syscall.h>
#  endif
#  include <unistd.h>
static int worker_pipe = -1;
#endif

static int
read_exact (void *buffer, size_t length)
{
  uint8_t *cursor = (uint8_t *) buffer;
  while (length)
    {
#if defined(_WIN32)
      DWORD transferred = 0;
      DWORD request = length > 0x7fffffffu ? 0x7fffffffu : (DWORD) length;
      if (!ReadFile (worker_pipe, cursor, request, &transferred, NULL)
          || transferred == 0)
        return 0;
      cursor += transferred;
      length -= transferred;
#else
      ssize_t transferred = read (worker_pipe, cursor, length);
      if (transferred < 0 && errno == EINTR)
        continue;
      if (transferred <= 0)
        return 0;
      cursor += (size_t) transferred;
      length -= (size_t) transferred;
#endif
    }
  return 1;
}

static int
write_exact (const void *buffer, size_t length)
{
  const uint8_t *cursor = (const uint8_t *) buffer;
  while (length)
    {
#if defined(_WIN32)
      DWORD transferred = 0;
      DWORD request = length > 0x7fffffffu ? 0x7fffffffu : (DWORD) length;
      if (!WriteFile (worker_pipe, cursor, request, &transferred, NULL)
          || transferred == 0)
        return 0;
      cursor += transferred;
      length -= transferred;
#else
      ssize_t transferred = write (worker_pipe, cursor, length);
      if (transferred < 0 && errno == EINTR)
        continue;
      if (transferred <= 0)
        return 0;
      cursor += (size_t) transferred;
      length -= (size_t) transferred;
#endif
    }
  return 1;
}

#if !defined(_WIN32)
static void
close_inherited_descriptors (void)
{
  (void) close (STDIN_FILENO);
  (void) close (STDOUT_FILENO);
#  if defined(__linux__) && defined(SYS_close_range)
  if (syscall (SYS_close_range, 4u, UINT_MAX, 0u) == 0)
    return;
#  endif
  {
    long maximum = sysconf (_SC_OPEN_MAX);
    if (maximum < 0 || maximum > 65536)
      maximum = 65536;
    for (int descriptor = 4; descriptor < maximum; ++descriptor)
      (void) close (descriptor);
  }
}

static int
apply_resource_limit (int resource, rlim_t requested)
{
  struct rlimit limit;
  if (getrlimit (resource, &limit) != 0)
    return 0;
  if (limit.rlim_max > requested)
    limit.rlim_max = requested;
  if (limit.rlim_cur > limit.rlim_max)
    limit.rlim_cur = limit.rlim_max;
  return setrlimit (resource, &limit) == 0;
}
#endif

static uint16_t
get_u16 (const uint8_t *bytes)
{
  return (uint16_t) (((uint16_t) bytes[0] << 8) | bytes[1]);
}

static uint32_t
get_u32 (const uint8_t *bytes)
{
  return ((uint32_t) bytes[0] << 24) | ((uint32_t) bytes[1] << 16)
    | ((uint32_t) bytes[2] << 8) | bytes[3];
}

static uint64_t
get_u64 (const uint8_t *bytes)
{
  return ((uint64_t) get_u32 (bytes) << 32) | get_u32 (bytes + 4);
}

static void
put_u32 (uint8_t *bytes, uint32_t value)
{
  bytes[0] = (uint8_t) (value >> 24);
  bytes[1] = (uint8_t) (value >> 16);
  bytes[2] = (uint8_t) (value >> 8);
  bytes[3] = (uint8_t) value;
}

static void
put_u64 (uint8_t *bytes, uint64_t value)
{
  put_u32 (bytes, (uint32_t) (value >> 32));
  put_u32 (bytes + 4, (uint32_t) value);
}

static int
send_response (uint16_t operation, uint64_t request_id, wasm3_status status,
               const uint8_t *payload, uint32_t payload_length)
{
  uint8_t frame[WASM3_WORKER_HEADER_SIZE];
  wasm3_worker_header header;
  header.operation = operation;
  header.request_id = request_id;
  header.payload_length = payload_length;
  header.status = status;
  if (!wasm3_worker_header_encode (frame, &header, 1)
      || !write_exact (frame, sizeof (frame)))
    return 0;
  return payload_length == 0 || write_exact (payload, payload_length);
}

static int
valid_export_name (const uint8_t *name, uint16_t length)
{
  if (length == 0 || length > 255 || !wasm3_worker_utf8_valid (name, length))
    return 0;
  return 1;
}

static int
worker_loop (void)
{
  wasm3_module module = { 0 };
  uint64_t last_request_id = 0;
  int initialized = 0;
  char error_text[256];

  for (;;)
    {
      uint8_t raw_header[WASM3_WORKER_HEADER_SIZE];
      wasm3_worker_header header;
      uint8_t *payload = NULL;
      wasm3_status status = WASM3_STATUS_OK;
      uint8_t response[64];
      uint32_t response_length = 0;
      int keep_running = 1;

      if (!read_exact (raw_header, sizeof (raw_header))
          || !wasm3_worker_header_decode (&header, raw_header, 0)
          || header.request_id <= last_request_id)
        break;
      last_request_id = header.request_id;
      if (header.payload_length)
        {
          payload = (uint8_t *) malloc (header.payload_length);
          if (!payload || !read_exact (payload, header.payload_length))
            {
              free (payload);
              break;
            }
        }
      error_text[0] = '\0';

      if (!initialized && header.operation != WASM3_WORKER_OP_INITIALIZE)
        {
          free (payload);
          break;
        }
      if (initialized && header.operation == WASM3_WORKER_OP_INITIALIZE)
        {
          free (payload);
          break;
        }

      if (header.operation == WASM3_WORKER_OP_INITIALIZE)
        {
          uint32_t module_size;
          if (header.payload_length < 5)
            {
              free (payload);
              break;
            }
          module_size = get_u32 (payload);
          if (!module_size || module_size > 16u * 1024u * 1024u
              || header.payload_length != module_size + 4u)
            {
              free (payload);
              break;
            }
          status = wasm3_worker_module_load_bytes (&module, payload + 4,
                                                    module_size, error_text,
                                                    sizeof (error_text));
          initialized = status == WASM3_STATUS_OK;
          if (status != WASM3_STATUS_OK)
            {
              fprintf (stderr, "wasm3 worker initialization failed: %s\n",
                       error_text);
              keep_running = 0;
            }
        }
      else if (header.operation == WASM3_WORKER_OP_SCALAR
               || header.operation == WASM3_WORKER_OP_ARRAY)
        {
          uint16_t name_length;
          char name[256];
          if (header.payload_length < 2)
            {
              free (payload);
              break;
            }
          name_length = get_u16 (payload);
          if (name_length > header.payload_length - 2u
              || !valid_export_name (payload + 2, name_length))
            {
              free (payload);
              break;
            }
          memcpy (name, payload + 2, name_length);
          name[name_length] = '\0';
          if (header.operation == WASM3_WORKER_OP_SCALAR)
            {
              uint64_t input_bits;
              double input;
              double output = 0.0;
              if (header.payload_length != 2u + name_length + 8u)
                {
                  free (payload);
                  break;
                }
              input_bits = get_u64 (payload + 2 + name_length);
              memcpy (&input, &input_bits, sizeof (input));
              status = wasm3_call_scalar (&module, name, input, &output,
                                          error_text, sizeof (error_text));
              if (status == WASM3_STATUS_OK)
                {
                  uint64_t output_bits;
                  memcpy (&output_bits, &output, sizeof (output_bits));
                  put_u64 (response, output_bits);
                  response_length = 8;
                }
            }
          else
            {
              uint16_t count;
              double values[8];
              if (header.payload_length < 4u + name_length)
                {
                  free (payload);
                  break;
                }
              count = get_u16 (payload + 2 + name_length);
              if (!count || count > 8
                  || header.payload_length != 4u + name_length + 8u * count)
                {
                  free (payload);
                  break;
                }
              for (uint16_t i = 0; i < count; ++i)
                {
                  uint64_t bits = get_u64 (payload + 4 + name_length + 8u * i);
                  memcpy (&values[i], &bits, sizeof (bits));
                }
              status = wasm3_call_array (&module, name, values, count,
                                         error_text, sizeof (error_text));
              if (status == WASM3_STATUS_OK)
                {
                  for (uint16_t i = 0; i < count; ++i)
                    {
                      uint64_t bits;
                      memcpy (&bits, &values[i], sizeof (bits));
                      put_u64 (response + 8u * i, bits);
                    }
                  response_length = 8u * count;
                }
            }
          if (status != WASM3_STATUS_OK)
            fprintf (stderr, "wasm3 worker call failed: %s\n", error_text);
        }
      else if (header.operation == WASM3_WORKER_OP_SHUTDOWN)
        keep_running = 0;
      else
        {
          free (payload);
          break;
        }

      free (payload);
      if (status != WASM3_STATUS_OK)
        {
          size_t diagnostic_length = strlen (error_text);
          if (diagnostic_length > 255)
            {
              diagnostic_length = 255;
              while (diagnostic_length > 0
                     && (((const uint8_t *) error_text)[diagnostic_length]
                         & 0xc0) == 0x80)
                --diagnostic_length;
            }
          response_length = (uint32_t) diagnostic_length;
          if (!send_response (header.operation, header.request_id, status,
                              (const uint8_t *) error_text, response_length))
            break;
          if (!keep_running)
            {
              wasm3_module_free (&module);
              return 0;
            }
          continue;
        }
      if (!send_response (header.operation, header.request_id, status,
                          response, response_length))
        break;
      if (!keep_running)
        {
          wasm3_module_free (&module);
          return 0;
        }
    }
  wasm3_module_free (&module);
  return 1;
}

int
main (int argc, char **argv)
{
#if defined(_WIN32)
  char pipe_name[512];
  if (argc != 3 || strcmp (argv[1], "--pipe") != 0
      || strlen (argv[2]) >= sizeof (pipe_name))
    return 64;
  strcpy (pipe_name, argv[2]);
  worker_pipe = CreateFileA (pipe_name, GENERIC_READ | GENERIC_WRITE, 0,
                             NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
  if (worker_pipe == INVALID_HANDLE_VALUE)
    return 65;
#else
  char *end = NULL;
  long descriptor;
  if (argc != 3 || strcmp (argv[1], "--fd") != 0)
    return 64;
  errno = 0;
  descriptor = strtol (argv[2], &end, 10);
  if (errno || !end || *end || descriptor < 3 || descriptor > 1024)
    return 64;
  worker_pipe = (int) descriptor;
  close_inherited_descriptors ();
#if defined(__APPLE__) && defined(RLIMIT_DATA)
  /* Darwin rejects the 128 MiB ceiling for its worker process data segment. */
  if (!apply_resource_limit (RLIMIT_DATA, (rlim_t) 512u * 1024u * 1024u))
    {
      fprintf (stderr, "WASM3_WORKER_LIMIT_ERROR=RLIMIT_DATA errno=%d\n", errno);
      return 66;
    }
#elif defined(RLIMIT_AS)
  if (!apply_resource_limit (RLIMIT_AS, (rlim_t) 128u * 1024u * 1024u))
    {
      fprintf (stderr, "WASM3_WORKER_LIMIT_ERROR=RLIMIT_AS errno=%d\n", errno);
      return 66;
    }
#elif defined(RLIMIT_DATA)
  if (!apply_resource_limit (RLIMIT_DATA, (rlim_t) 128u * 1024u * 1024u))
    {
      fprintf (stderr, "WASM3_WORKER_LIMIT_ERROR=RLIMIT_DATA errno=%d\n", errno);
      return 66;
    }
#endif
  if (!apply_resource_limit (RLIMIT_STACK, (rlim_t) 8u * 1024u * 1024u)
      || !apply_resource_limit (RLIMIT_CPU, (rlim_t) 10))
    {
      fprintf (stderr, "WASM3_WORKER_LIMIT_ERROR=STACK_OR_CPU errno=%d\n", errno);
      return 66;
    }
#endif
  return worker_loop ();
}
