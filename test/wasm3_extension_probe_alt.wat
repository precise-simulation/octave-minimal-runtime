(module
  (memory (export "memory") 1 256)
  (data (i32.const 64) "\2a")

  (func (export "abi_version") (result i32)
    i32.const 1)

  (func (export "add_one") (param $value f64) (result f64)
    local.get $value
    f64.const 2
    f64.add)

  (func (export "identity") (param $value f64) (result f64)
    local.get $value)

  (func (export "add_one_array") (param $pointer i32) (param $count i32)
    (local $index i32)
    (local $address i32)
    i32.const 1
    memory.grow
    drop
    i32.const 0
    local.set $index
    (block $done
      (loop $loop
        local.get $index
        local.get $count
        i32.ge_u
        br_if $done
        local.get $pointer
        local.get $index
        i32.const 8
        i32.mul
        i32.add
        local.tee $address
        local.get $address
        f64.load
        f64.const 2
        f64.add
        f64.store
        local.get $index
        i32.const 1
        i32.add
        local.set $index
        br $loop))
    i32.const 64
    i32.load8_u
    i32.const 42
    i32.ne
    if
      unreachable
    end)
)
