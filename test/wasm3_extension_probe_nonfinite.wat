(module
  (memory (export "memory") 1 256)

  (func (export "abi_version") (result i32)
    i32.const 1)

  (func (export "add_one") (param $value f64) (result f64)
    f64.const inf)

  (func (export "add_one_array") (param $pointer i32) (param $count i32)
    local.get $pointer
    f64.const inf
    f64.store)
)
