program flang_wasm_runtime_smoke
  implicit none
  integer, allocatable :: values(:)
  integer, pointer :: pointed(:)
  integer(8) :: wide
  logical :: exists
  integer :: total

  allocate(values(5))
  values = [1, 2, 3, 4, 5]
  total = sum(values)
  if (total /= 15) error stop "SUM/allocatable descriptor failed"

  allocate(pointed(2))
  pointed = [7, 9]
  if (pointed(1) /= 7 .or. pointed(2) /= 9) error stop "POINTER descriptor failed"

  wide = 42_8
  inquire(file="wasm-runtime-file-that-does-not-exist.tmp", exist=exists)
  if (exists) error stop "INQUIRE unexpectedly found missing file"

  print *, "sum=", total
  print *, "pointer=", pointed(1), ",", pointed(2)
  print *, "integer8=", wide
  print *, "inquire=", exists
  deallocate(values)
  deallocate(pointed)
end program flang_wasm_runtime_smoke
