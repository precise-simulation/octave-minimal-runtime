#include "wasm3_policy_fuzz.h"

#include <stdio.h>
#include <string.h>

typedef struct
{
  const uint8_t *bytes;
  uint32_t size;
  wasm3_status expected_status;
} fuzz_seed;

static const uint8_t seed_empty[] =
  { 0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00 };
static const uint8_t seed_memory[] =
  { 0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    0x05, 0x04, 0x01, 0x01, 0x01, 0x04 };
static const uint8_t seed_empty_imports[] =
  { 0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    0x02, 0x01, 0x00 };
static const uint8_t seed_nonempty_imports[] =
  { 0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    0x02, 0x01, 0x01 };
static const uint8_t seed_truncated_memory[] =
  { 0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    0x05, 0x03, 0x01, 0x01 };
static const uint8_t seed_overlong_section_size[] =
  { 0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    0x05, 0x81, 0x00, 0x00 };
static const uint8_t seed_bad_memory_limits[] =
  { 0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    0x05, 0x04, 0x01, 0x01, 0x02, 0x01 };
static const uint8_t seed_duplicate_sections[] =
  { 0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    0x05, 0x01, 0x00, 0x05, 0x01, 0x00 };

static uint32_t
next_random (uint32_t *state)
{
  *state ^= *state << 13;
  *state ^= *state >> 17;
  *state ^= *state << 5;
  return *state;
}

static void
exercise (const uint8_t *bytes, uint32_t size)
{
  char error_text[96];
  (void) wasm3_validate_binary_policy (bytes, size, error_text,
                                       sizeof (error_text));
}

#ifdef WASM3_LIBFUZZER
int
LLVMFuzzerTestOneInput (const uint8_t *data, size_t size)
{
  if (size <= UINT32_MAX)
    exercise (data, (uint32_t) size);
  return 0;
}
#else
int
main (void)
{
  static const fuzz_seed seeds[] = {
    { seed_empty, sizeof (seed_empty), WASM3_STATUS_OK },
    { seed_memory, sizeof (seed_memory), WASM3_STATUS_OK },
    { seed_empty_imports, sizeof (seed_empty_imports), WASM3_STATUS_OK },
    { seed_nonempty_imports, sizeof (seed_nonempty_imports),
      WASM3_STATUS_UNSUPPORTED_IMPORT },
    { seed_truncated_memory, sizeof (seed_truncated_memory),
      WASM3_STATUS_INVALID_MODULE },
    { seed_overlong_section_size, sizeof (seed_overlong_section_size),
      WASM3_STATUS_INVALID_MODULE },
    { seed_bad_memory_limits, sizeof (seed_bad_memory_limits),
      WASM3_STATUS_RESOURCE_LIMIT },
    { seed_duplicate_sections, sizeof (seed_duplicate_sections),
      WASM3_STATUS_INVALID_MODULE }
  };
  uint8_t mutated[128];
  uint32_t random_state = UINT32_C (0x6d3a91e7);
  uint32_t iterations = 0;
  char error_text[96];

  if (wasm3_validate_binary_policy (NULL, 8, error_text,
                                    sizeof (error_text))
      != WASM3_STATUS_INVALID_ARGUMENT
      || wasm3_validate_binary_policy (seed_empty, UINT32_C (16) * 1024 * 1024 + 1,
                                       error_text, sizeof (error_text))
      != WASM3_STATUS_RESOURCE_LIMIT)
    {
      fputs ("WASM3_POLICY_FUZZ_INPUT_GUARD=fail\n", stderr);
      return 1;
    }

  for (size_t seed_index = 0;
       seed_index < sizeof (seeds) / sizeof (seeds[0]); ++seed_index)
    {
      const fuzz_seed *seed = &seeds[seed_index];
      if (wasm3_validate_binary_policy (seed->bytes, seed->size, error_text,
                                        sizeof (error_text))
          != seed->expected_status)
        {
          fprintf (stderr, "WASM3_POLICY_FUZZ_SEED_STATUS=fail index=%u\n",
                   (unsigned int) seed_index);
          return 2;
        }
      for (uint32_t iteration = 0; iteration < 4096; ++iteration)
        {
          uint32_t random_value = next_random (&random_state);
          uint32_t size = seed->size;
          memcpy (mutated, seed->bytes, size);
          switch (iteration % 5)
            {
            case 0:
              mutated[random_value % size] ^= (uint8_t) (1u << (random_value >> 8 & 7));
              break;
            case 1:
              size = random_value % (size + 1);
              break;
            case 2:
              if (size < sizeof (mutated))
                mutated[size++] = (uint8_t) (random_value >> 16);
              break;
            case 3:
              mutated[random_value % size] = (uint8_t) (random_value >> 24);
              break;
            default:
              if (size > 8)
                {
                  uint32_t position = 8 + random_value % (size - 8);
                  mutated[position] = (uint8_t) random_value;
                  mutated[position - 1] = (uint8_t) (random_value >> 8);
                }
              break;
            }
          exercise (mutated, size);
          ++iterations;
        }
    }

  /* Also exercise short arbitrary headers and maximal five-byte LEB forms. */
  for (uint32_t iteration = 0; iteration < 8192; ++iteration)
    {
      uint32_t size = next_random (&random_state) % sizeof (mutated);
      for (uint32_t i = 0; i < size; ++i)
        mutated[i] = (uint8_t) next_random (&random_state);
      exercise (mutated, size);
      ++iterations;
    }

  printf ("WASM3_POLICY_FUZZ_ITERATIONS=%u\n", iterations);
  return 0;
}
#endif
