(module
  (memory (export "memory") 1 256)

  (func $spin
    (loop $forever
      br $forever))
  (start $spin)

  (func (export "abi_version") (result i32)
    i32.const 1)

  (func (export "add_one") (param $value f64) (result f64)
    local.get $value)

  (func (export "add_one_array") (param $pointer i32) (param $count i32))

)
