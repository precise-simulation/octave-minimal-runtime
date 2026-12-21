#include <dlfcn.h>
#include <cstdio>
#include <stdexcept>
#include <string>
#include <vector>

using probe_fn = int (*)();
using throw_fn = void (*)();

int main() {
  /* Retain the C++ runtime symbols that a side module will also use. */
  std::vector<int> values{20, 22};
  std::string label = "Octave";
  std::runtime_error runtime_probe("main-module-runtime");
  if (values[0] + values[1] != 42 || label.size() != 6 || runtime_probe.what() == nullptr) return 14;
  try { throw std::runtime_error("main-module-throw"); } catch (const std::runtime_error&) { }

  void *handle = dlopen("/libprobe.so", RTLD_NOW);
  if (!handle) {
    std::fprintf(stderr, "dlopen failed: %s\n", dlerror());
    return 10;
  }

  dlerror();
  auto probe = reinterpret_cast<probe_fn>(dlsym(handle, "wasm_probe_value"));
  const char *error = dlerror();
  if (error || !probe) {
    std::fprintf(stderr, "dlsym failed: %s\n", error ? error : "null symbol");
    return 11;
  }

  if (probe() != 42) {
    std::fprintf(stderr, "unexpected side-module result\n");
    return 12;
  }

  if (dlclose(handle) != 0) {
    std::fprintf(stderr, "dlclose failed: %s\n", dlerror());
    return 13;
  }

  std::puts("WASM_CPP_DLOPEN_SMOKE=pass");
  return 0;
}
