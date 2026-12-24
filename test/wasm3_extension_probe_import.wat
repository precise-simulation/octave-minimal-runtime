(module
  (import "env" "host_clock" (func))
  (memory 1 256)
  (func (export "abi_version") (result i32)
    i32.const 1)
)
