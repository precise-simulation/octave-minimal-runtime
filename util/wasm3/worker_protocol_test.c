#include "worker_protocol.h"

#include <stdio.h>
#include <string.h>

int
main (void)
{
  uint8_t bytes[WASM3_WORKER_HEADER_SIZE];
  wasm3_worker_header source = { WASM3_WORKER_OP_SCALAR, UINT64_C (0x102030405),
                                 19, 0 };
  wasm3_worker_header decoded;

  if (!wasm3_worker_header_encode (bytes, &source, 0)
      || memcmp (bytes, "W3WK\0\1\0\2", 8) != 0
      || !wasm3_worker_header_decode (&decoded, bytes, 0)
      || decoded.operation != source.operation
      || decoded.request_id != source.request_id
      || decoded.payload_length != source.payload_length
      || decoded.status != 0)
    return 1;

  bytes[4] = 0;
  bytes[5] = 2;
  if (wasm3_worker_header_decode (&decoded, bytes, 0))
    return 2;
  if (!wasm3_worker_header_encode (bytes, &source, 0))
    return 3;
  bytes[6] = 0;
  bytes[7] = 5;
  if (wasm3_worker_header_decode (&decoded, bytes, 0))
    return 4;
  if (!wasm3_worker_header_encode (bytes, &source, 0))
    return 5;
  bytes[0] ^= 1;
  if (wasm3_worker_header_decode (&decoded, bytes, 0))
    return 6;
  if (!wasm3_worker_header_encode (bytes, &source, 0))
    return 7;
  bytes[20] = 0xff;
  bytes[21] = 0xff;
  bytes[22] = 0xff;
  bytes[23] = 0x7f;
  if (wasm3_worker_header_decode (&decoded, bytes, 1))
    return 8;
  if (!wasm3_worker_header_encode (bytes, &source, 0))
    return 9;
  bytes[23] = 1;
  if (wasm3_worker_header_decode (&decoded, bytes, 0))
    return 10;
  source.request_id = 0;
  if (wasm3_worker_header_encode (bytes, &source, 0))
    return 11;
  source.request_id = 1;
  source.payload_length = WASM3_WORKER_MAX_PAYLOAD + 1u;
  if (wasm3_worker_header_encode (bytes, &source, 0))
    return 12;
  source.operation = WASM3_WORKER_OP_SCALAR;
  source.payload_length = 0;
  source.status = -9;
  if (!wasm3_worker_header_encode (bytes, &source, 1)
      || !wasm3_worker_header_decode (&decoded, bytes, 1)
      || decoded.status != -9 || decoded.payload_length != 0)
    return 13;
  source.payload_length = 18;
  if (!wasm3_worker_header_encode (bytes, &source, 1)
      || !wasm3_worker_header_decode (&decoded, bytes, 1)
      || decoded.payload_length != 18)
    return 14;
  source.payload_length = 256;
  if (wasm3_worker_header_encode (bytes, &source, 1))
    return 15;
  source.status = -14;
  if (wasm3_worker_header_encode (bytes, &source, 1))
    return 16;
  source.status = 0;
  source.operation = WASM3_WORKER_OP_ARRAY;
  source.payload_length = 7;
  if (wasm3_worker_header_encode (bytes, &source, 1))
    return 17;
  {
    static const uint8_t valid_utf8[] = { 'a', 0xc3, 0xa9, 0xf0, 0x9f, 0x8c, 0x8d };
    static const uint8_t invalid_utf8[] = { 0xc0, 0x80 };
    if (!wasm3_worker_utf8_valid (valid_utf8, sizeof (valid_utf8))
        || wasm3_worker_utf8_valid (invalid_utf8, sizeof (invalid_utf8)))
      return 18;
  }
  puts ("WASM3_WORKER_PROTOCOL=pass");
  return 0;
}
