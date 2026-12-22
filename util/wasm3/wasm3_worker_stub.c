#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#  define _POSIX_C_SOURCE 200809L
#endif

#include "worker_protocol.h"
#include "wasm3_extension_runtime.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#  ifndef _WIN32_WINNT
#    define _WIN32_WINNT 0x0601
#  endif
#  define WIN32_LEAN_AND_MEAN
#  include <windows.h>
static HANDLE channel = INVALID_HANDLE_VALUE;
#else
#  include <errno.h>
#  include <time.h>
#  include <unistd.h>
static int channel = -1;
#endif

static int
read_exact (void *buffer, size_t length)
{
  uint8_t *cursor = (uint8_t *) buffer;
  while (length)
    {
#if defined(_WIN32)
      DWORD count = 0;
      if (!ReadFile (channel, cursor, (DWORD) length, &count, NULL) || !count)
        return 0;
      cursor += count;
      length -= count;
#else
      ssize_t count = read (channel, cursor, length);
      if (count < 0 && errno == EINTR)
        continue;
      if (count <= 0)
        return 0;
      cursor += count;
      length -= (size_t) count;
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
      DWORD count = 0;
      if (!WriteFile (channel, cursor, (DWORD) length, &count, NULL) || !count)
        return 0;
      cursor += count;
      length -= count;
#else
      ssize_t count = write (channel, cursor, length);
      if (count < 0 && errno == EINTR)
        continue;
      if (count <= 0)
        return 0;
      cursor += count;
      length -= (size_t) count;
#endif
    }
  return 1;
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
put_u64 (uint8_t *bytes, uint64_t value)
{
  for (unsigned int i = 0; i < 8; ++i)
    bytes[i] = (uint8_t) (value >> (56 - 8 * i));
}

static int
respond (const wasm3_worker_header *request, int32_t status,
         const uint8_t *payload, uint32_t length, uint64_t request_id)
{
  uint8_t raw[WASM3_WORKER_HEADER_SIZE];
  wasm3_worker_header response;
  response.operation = request->operation;
  response.request_id = request_id;
  response.payload_length = length;
  response.status = status;
  if (!wasm3_worker_header_encode (raw, &response, 1)
      || !write_exact (raw, sizeof (raw)))
    return 0;
  return !length || write_exact (payload, length);
}

static void
stall_worker (void)
{
#if defined(_WIN32)
  Sleep (1500);
#else
  struct timespec delay = { 1, 500000000 };
  while (nanosleep (&delay, &delay) != 0 && errno == EINTR)
    ;
#endif
}

static void
stall_startup (void)
{
#if defined(_WIN32)
  Sleep (6000);
#else
  struct timespec delay = { 6, 0 };
  while (nanosleep (&delay, &delay) != 0 && errno == EINTR)
    ;
#endif
}

int
main (int argc, char **argv)
{
  const char *mode = strstr (argv[0], "stub-");
  uint64_t last_id = 0;
  if (!mode)
    return 64;
  mode += 5;
  {
    char *extension = strrchr ((char *) mode, '.');
    if (extension)
      *extension = '\0';
  }
  if (strcmp (mode, "startup-stall") == 0)
    stall_startup ();
#if defined(_WIN32)
  if (argc != 3 || strcmp (argv[1], "--pipe") != 0)
    return 64;
  channel = CreateFileA (argv[2], GENERIC_READ | GENERIC_WRITE, 0, NULL,
                         OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
  if (channel == INVALID_HANDLE_VALUE)
    return 65;
#else
  if (argc != 3 || strcmp (argv[1], "--fd") != 0)
    return 64;
  channel = atoi (argv[2]);
#endif
  for (;;)
    {
      uint8_t raw[WASM3_WORKER_HEADER_SIZE];
      wasm3_worker_header request;
      uint8_t *payload = NULL;
      if (!read_exact (raw, sizeof (raw))
          || !wasm3_worker_header_decode (&request, raw, 0)
          || request.request_id <= last_id)
        return 1;
      if (request.payload_length)
        {
          payload = (uint8_t *) malloc (request.payload_length);
          if (!payload || !read_exact (payload, request.payload_length))
            {
              free (payload);
              return 1;
            }
        }
      last_id = request.request_id;
      if (request.operation == WASM3_WORKER_OP_INITIALIZE)
        {
          int32_t status = strcmp (mode, "init-fail") == 0
            ? WASM3_STATUS_INVALID_MODULE : WASM3_STATUS_OK;
          static const uint8_t diagnostic[] = "stub initialization failed";
          if (!respond (&request, status,
                        status == WASM3_STATUS_OK ? NULL : diagnostic,
                        status == WASM3_STATUS_OK ? 0 : sizeof (diagnostic) - 1,
                        request.request_id))
            {
              free (payload);
              return 2;
            }
          if (status != WASM3_STATUS_OK)
            {
              free (payload);
              return 0;
            }
        }
      else if (request.operation == WASM3_WORKER_OP_SCALAR)
        {
          uint16_t name_length = (uint16_t) (((uint16_t) payload[0] << 8) | payload[1]);
          uint64_t input_bits;
          uint64_t output_bits;
          double input;
          double output;
          uint8_t result[8];
          if (strcmp (mode, "stall") == 0)
            stall_worker ();
          if (strcmp (mode, "crash") == 0)
            {
              free (payload);
              return 9;
            }
          if (strcmp (mode, "call-error") == 0)
            {
              static const uint8_t diagnostic[] = "stub trap diagnostic";
              int ok = respond (&request, WASM3_STATUS_TRAP, diagnostic,
                                sizeof (diagnostic) - 1, request.request_id);
              free (payload);
              if (!ok)
                return 10;
              continue;
            }
          if (strcmp (mode, "truncated") == 0)
            {
              (void) write_exact (raw, 8);
              free (payload);
              return 0;
            }
          input_bits = get_u64 (payload + 2 + name_length);
          memcpy (&input, &input_bits, sizeof (input));
          output = input + 1.0;
          memcpy (&output_bits, &output, sizeof (output_bits));
          put_u64 (result, output_bits);
          if (!respond (&request, WASM3_STATUS_OK, result, 8,
                        strcmp (mode, "malformed") == 0
                        ? request.request_id + 1 : request.request_id))
            {
              free (payload);
              return 3;
            }
        }
      else if (request.operation == WASM3_WORKER_OP_ARRAY)
        {
          uint16_t name_length = (uint16_t) (((uint16_t) payload[0] << 8) | payload[1]);
          uint16_t count = (uint16_t) (((uint16_t) payload[2 + name_length] << 8)
                                       | payload[3 + name_length]);
          uint8_t result[64];
          for (uint16_t i = 0; i < count; ++i)
            {
              uint64_t bits = get_u64 (payload + 4 + name_length + 8u * i);
              double value;
              memcpy (&value, &bits, sizeof (value));
              value += 1.0;
              memcpy (&bits, &value, sizeof (bits));
              put_u64 (result + 8u * i, bits);
            }
          if (!respond (&request, WASM3_STATUS_OK, result, 8u * count,
                        request.request_id))
            {
              free (payload);
              return 4;
            }
        }
      else if (request.operation == WASM3_WORKER_OP_SHUTDOWN)
        {
          (void) respond (&request, WASM3_STATUS_OK, NULL, 0, request.request_id);
          free (payload);
          return 0;
        }
      else
        {
          free (payload);
          return 5;
        }
      free (payload);
    }
}
