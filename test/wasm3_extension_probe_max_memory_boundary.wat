(module
  (memory (export "memory") 1 256)

  (func $verify_memory_limit
    i32.const 255
    memory.grow
    i32.const 1
    i32.ne
    if
      unreachable
    end
    i32.const 1
    memory.grow
    i32.const -1
    i32.ne
    if
      unreachable
    end)
  (start $verify_memory_limit)

  (func (export "abi_version") (result i32)
    i32.const 1)

  (func (export "add_one_array") (param $pointer i32) (param $count i32))
)
