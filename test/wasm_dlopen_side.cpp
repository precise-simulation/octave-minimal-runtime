#include <emscripten/emscripten.h>
#include <stdexcept>
#include <string>
#include <vector>

/* SIDE_MODULE=2 performs DCE; retain the C ABI entry point for dlsym. */
extern "C" EMSCRIPTEN_KEEPALIVE int wasm_probe_value() {
  std::vector<int> values{40, 2};
  std::string label = "Octave";
  return label.size() == 6 ? values[0] + values[1] : 0;
}

extern "C" EMSCRIPTEN_KEEPALIVE void wasm_probe_throw() {
  throw std::runtime_error("side-module-exception");
}
