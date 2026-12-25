#define PCRE2_CODE_UNIT_WIDTH 8
#include <pcre2.h>
#include <zlib.h>

#include <rapidjson/document.h>
#include <amd.h>
#include <umfpack.h>

#include <cmath>
#include <cstring>
#include <cstdio>

int main() {
  int error_code = 0;
  PCRE2_SIZE error_offset = 0;
  pcre2_code *pattern = pcre2_compile(
      reinterpret_cast<PCRE2_SPTR>("^wasm([0-9]+)$"), PCRE2_ZERO_TERMINATED,
      0, &error_code, &error_offset, nullptr);
  if (!pattern) return 10;
  pcre2_match_data *match = pcre2_match_data_create_from_pattern(pattern, nullptr);
  int matched = pcre2_match(pattern,
      reinterpret_cast<PCRE2_SPTR>("wasm32"), 6, 0, 0, match, nullptr);
  pcre2_match_data_free(match);
  pcre2_code_free(pattern);
  if (matched < 2) return 11;
  std::puts("pcre2-8-unicode=pass");

  const char input[] = "Octave wasm32 dependency smoke";
  unsigned char compressed[128];
  unsigned char restored[128];
  uLongf compressed_size = sizeof(compressed);
  uLongf restored_size = sizeof(restored);
  if (compress2(compressed, &compressed_size,
                reinterpret_cast<const Bytef *>(input), sizeof(input),
                Z_BEST_COMPRESSION) != Z_OK) return 12;
  if (uncompress(restored, &restored_size, compressed, compressed_size) != Z_OK ||
      restored_size != sizeof(input) || std::memcmp(restored, input, sizeof(input)))
    return 13;
  std::puts("zlib-compress-roundtrip=pass");

  rapidjson::Document document;
  document.Parse("{\"target\":\"wasm32\",\"bits\":32}");
  if (document.HasParseError() || !document["target"].IsString() ||
      std::strcmp(document["target"].GetString(), "wasm32") ||
      document["bits"].GetInt() != 32) return 14;
  std::puts("rapidjson-parse=pass");

  {
    int ap[] = {0, 2, 4, 6};
    int ai[] = {1, 2, 0, 2, 0, 1};
    int permutation[3] = {-1, -1, -1};
    double control[AMD_CONTROL];
    double info[AMD_INFO];
    amd_defaults(control);
    if (amd_order(3, ap, ai, permutation, control, info) != AMD_OK) return 15;
    bool seen[3] = {false, false, false};
    for (int value : permutation) {
      if (value < 0 || value >= 3 || seen[value]) return 16;
      seen[value] = true;
    }
  }
  std::puts("suitesparse-amd-order=pass");

  {
    int ap[] = {0, 2, 4};
    int ai[] = {0, 1, 0, 1};
    double ax[] = {4.0, 1.0, 2.0, 3.0};
    double rhs[] = {1.0, 2.0};
    double solution[] = {0.0, 0.0};
    void *symbolic = nullptr;
    void *numeric = nullptr;
    int status = umfpack_di_symbolic(2, 2, ap, ai, ax, &symbolic, nullptr, nullptr);
    if (status != UMFPACK_OK) return 17;
    status = umfpack_di_numeric(ap, ai, ax, symbolic, &numeric, nullptr, nullptr);
    umfpack_di_free_symbolic(&symbolic);
    if (status != UMFPACK_OK) return 18;
    status = umfpack_di_solve(UMFPACK_A, ap, ai, ax, solution, rhs,
                              numeric, nullptr, nullptr);
    umfpack_di_free_numeric(&numeric);
    if (status != UMFPACK_OK || std::fabs(solution[0] + 0.1) > 1e-11 ||
        std::fabs(solution[1] - 0.7) > 1e-11) return 19;
  }
  std::puts("suitesparse-umfpack-solve=pass");
  std::puts("WASM_CORE_DEPENDENCIES=pass");
  return 0;
}
