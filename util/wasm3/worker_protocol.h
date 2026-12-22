#ifndef WASM3_WORKER_PROTOCOL_H
#define WASM3_WORKER_PROTOCOL_H

#include <stddef.h>
#include <stdint.h>
#include <float.h>

#if DBL_MANT_DIG != 53 || DBL_MAX_EXP != 1024 || DBL_MIN_EXP != -1021
#  error "Wasm3 worker protocol requires IEEE-754 binary64 double values"
#endif
typedef char wasm3_worker_double_size_check[(sizeof (double) == 8) ? 1 : -1];

#define WASM3_WORKER_PROTOCOL_VERSION 1u
#define WASM3_WORKER_HEADER_SIZE 24u
#define WASM3_WORKER_MAX_PAYLOAD (16u * 1024u * 1024u + 256u)

typedef enum
{
  WASM3_WORKER_OP_INITIALIZE = 1,
  WASM3_WORKER_OP_SCALAR = 2,
  WASM3_WORKER_OP_ARRAY = 3,
  WASM3_WORKER_OP_SHUTDOWN = 4
} wasm3_worker_operation;

typedef struct
{
  uint16_t operation;
  uint64_t request_id;
  uint32_t payload_length;
  int32_t status;
} wasm3_worker_header;

/* Encode/decode the wire header without relying on native structure layout. */
int wasm3_worker_header_encode (uint8_t output[WASM3_WORKER_HEADER_SIZE],
                                const wasm3_worker_header *header,
                                int response);
int wasm3_worker_header_decode (wasm3_worker_header *header,
                                const uint8_t input[WASM3_WORKER_HEADER_SIZE],
                                int response);
int wasm3_worker_status_valid (int32_t status);
int wasm3_worker_utf8_valid (const uint8_t *bytes, size_t length);

#endif
