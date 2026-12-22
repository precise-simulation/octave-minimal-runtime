(module
  (memory (export "memory") 0 0)

  (func $verify_zero_maximum
    i32.const 1
    memory.grow
    i32.const -1
    i32.ne
    if
      unreachable
    end)
  (start $verify_zero_maximum)

  (func (export "abi_version") (result i32)
    i32.const 1)

  (func (export "add_one_array") (param $pointer i32) (param $count i32))
)
