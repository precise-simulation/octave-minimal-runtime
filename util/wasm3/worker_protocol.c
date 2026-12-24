#include "worker_protocol.h"

static void
put_u16 (uint8_t *out, uint16_t value)
{
  out[0] = (uint8_t) (value >> 8);
  out[1] = (uint8_t) value;
}

static void
put_u32 (uint8_t *out, uint32_t value)
{
  out[0] = (uint8_t) (value >> 24);
  out[1] = (uint8_t) (value >> 16);
  out[2] = (uint8_t) (value >> 8);
  out[3] = (uint8_t) value;
}

static void
put_u64 (uint8_t *out, uint64_t value)
{
  put_u32 (out, (uint32_t) (value >> 32));
  put_u32 (out + 4, (uint32_t) value);
}

static uint16_t
get_u16 (const uint8_t *in)
{
  return (uint16_t) (((uint16_t) in[0] << 8) | in[1]);
}

static uint32_t
get_u32 (const uint8_t *in)
{
  return ((uint32_t) in[0] << 24) | ((uint32_t) in[1] << 16)
    | ((uint32_t) in[2] << 8) | in[3];
}

static uint64_t
get_u64 (const uint8_t *in)
{
  return ((uint64_t) get_u32 (in) << 32) | get_u32 (in + 4);
}

int
wasm3_worker_status_valid (int32_t status)
{
  return status == 0 || (status <= -1 && status >= -13);
}

int
wasm3_worker_utf8_valid (const uint8_t *bytes, size_t length)
{
  size_t offset = 0;
  if (!bytes || length == 0)
    return 0;
  while (offset < length)
    {
      uint8_t first = bytes[offset++];
      if (first <= 0x7f)
        {
          if (first == 0)
            return 0;
        }
      else if (first >= 0xc2 && first <= 0xdf)
        {
          if (offset >= length || (bytes[offset++] & 0xc0) != 0x80)
            return 0;
        }
      else if (first >= 0xe0 && first <= 0xef)
        {
          uint8_t second;
          if (length - offset < 2)
            return 0;
          second = bytes[offset++];
          if ((second & 0xc0) != 0x80
              || (first == 0xe0 && second < 0xa0)
              || (first == 0xed && second >= 0xa0)
              || (bytes[offset++] & 0xc0) != 0x80)
            return 0;
        }
      else if (first >= 0xf0 && first <= 0xf4)
        {
          uint8_t second;
          if (length - offset < 3)
            return 0;
          second = bytes[offset++];
          if ((second & 0xc0) != 0x80
              || (first == 0xf0 && second < 0x90)
              || (first == 0xf4 && second > 0x8f)
              || (bytes[offset++] & 0xc0) != 0x80
              || (bytes[offset++] & 0xc0) != 0x80)
            return 0;
        }
      else
        return 0;
    }
  return 1;
}

static int
header_valid (const wasm3_worker_header *header, int response)
{
  if (!header || header->request_id == 0
      || header->payload_length > WASM3_WORKER_MAX_PAYLOAD
      || header->operation < WASM3_WORKER_OP_INITIALIZE
      || header->operation > WASM3_WORKER_OP_SHUTDOWN
      || !wasm3_worker_status_valid (header->status))
    return 0;
  if (!response && header->status != 0)
    return 0;
  if (response)
    {
      if (header->status != 0)
        return header->payload_length <= 255;
      if (header->operation == WASM3_WORKER_OP_INITIALIZE
          || header->operation == WASM3_WORKER_OP_SHUTDOWN)
        return header->payload_length == 0;
      if (header->operation == WASM3_WORKER_OP_SCALAR)
        return header->payload_length == 8;
      return header->payload_length >= 8 && header->payload_length <= 64
        && header->payload_length % 8 == 0;
    }
  if (header->operation == WASM3_WORKER_OP_SHUTDOWN)
    return header->payload_length == 0;
  if (header->operation == WASM3_WORKER_OP_INITIALIZE)
    return header->payload_length >= 5
      && header->payload_length <= 4u + 16u * 1024u * 1024u;
  if (header->operation == WASM3_WORKER_OP_SCALAR)
    return header->payload_length >= 11 && header->payload_length <= 265;
  if (header->operation == WASM3_WORKER_OP_ARRAY)
    return header->payload_length >= 13 && header->payload_length <= 323;
  return 1;
}

int
wasm3_worker_header_encode (uint8_t output[WASM3_WORKER_HEADER_SIZE],
                            const wasm3_worker_header *header, int response)
{
  if (!output || !header_valid (header, response))
    return 0;
  put_u32 (output, UINT32_C (0x5733574b));
  put_u16 (output + 4, WASM3_WORKER_PROTOCOL_VERSION);
  put_u16 (output + 6, header->operation);
  put_u64 (output + 8, header->request_id);
  put_u32 (output + 16, header->payload_length);
  put_u32 (output + 20, (uint32_t) header->status);
  return 1;
}

int
wasm3_worker_header_decode (wasm3_worker_header *header,
                            const uint8_t input[WASM3_WORKER_HEADER_SIZE],
                            int response)
{
  wasm3_worker_header decoded;
  uint32_t status_bits;
  if (!header || !input || get_u32 (input) != UINT32_C (0x5733574b)
      || get_u16 (input + 4) != WASM3_WORKER_PROTOCOL_VERSION)
    return 0;
  decoded.operation = get_u16 (input + 6);
  decoded.request_id = get_u64 (input + 8);
  decoded.payload_length = get_u32 (input + 16);
  status_bits = get_u32 (input + 20);
  if (status_bits == 0)
    decoded.status = 0;
  else if (status_bits >= UINT32_MAX - 12u)
    decoded.status = -(int32_t) (UINT32_MAX - status_bits + 1u);
  else
    return 0;
  if (!header_valid (&decoded, response))
    return 0;
  *header = decoded;
  return 1;
}
