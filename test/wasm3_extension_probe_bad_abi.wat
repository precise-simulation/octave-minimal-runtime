(module
  (memory (export "memory") 1 256)

  (func (export "abi_version") (result i32)
    i32.const 2)

  (func (export "add_one") (param $value f64) (result f64)
    local.get $value
    f64.const 1
    f64.add)
)
