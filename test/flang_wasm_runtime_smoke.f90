program flang_wasm_runtime_smoke
  implicit none
  integer, allocatable :: values(:)
  integer(8), allocatable :: wide_values(:)
  integer, pointer :: pointed(:)
  integer(8) :: wide, wide_total, wide_size
  integer(8) :: clock_count, clock_rate, clock_max, roundtrip
  logical :: exists, opened
  integer :: total, unit, unit_number
  character(len=256) :: unit_name

  allocate(values(5))
  values = [1, 2, 3, 4, 5]
  total = sum(values)
  if (total /= 15) error stop "SUM/allocatable descriptor failed"

  allocate(wide_values(3))
  wide_values = [11_8, 22_8, 33_8]
  wide_total = sum(wide_values)
  if (wide_total /= 66_8) error stop "SUM INTEGER(8) ABI failed"
  wide_size = size(wide_values, kind=8)
  if (wide_size /= 3_8) error stop "SIZE INTEGER(8) ABI failed"
  call system_clock(clock_count, clock_rate, clock_max)
  if (clock_rate <= 0_8) error stop "SYSTEM_CLOCK INTEGER(8) ABI failed"

  allocate(pointed(2))
  pointed = [7, 9]
  if (pointed(1) /= 7 .or. pointed(2) /= 9) error stop "POINTER descriptor failed"

  wide = 42_8
  inquire(file="wasm-runtime-file-that-does-not-exist.tmp", exist=exists)
  if (exists) error stop "INQUIRE unexpectedly found missing file"

  open(newunit=unit, file="flang-wasm-direct.tmp", status="replace", &
       access="direct", form="unformatted", recl=8)
  write(unit, rec=1) wide_total
  inquire(unit=unit, opened=opened, name=unit_name, number=unit_number)
  if (.not. opened .or. unit_number /= unit .or. len_trim(unit_name) == 0) &
       error stop "INQUIRE unit ABI failed"
  read(unit, rec=1) roundtrip
  if (roundtrip /= wide_total) error stop "DIRECT REC= ABI failed"
  print *, "direct=", roundtrip
  close(unit, status="delete")

  open(newunit=unit, file="flang-wasm-stream.tmp", status="replace", &
       access="stream", form="unformatted")
  write(unit, pos=1) wide_total
  read(unit, pos=1) roundtrip
  if (roundtrip /= wide_total) error stop "STREAM POS= ABI failed"
  close(unit, status="delete")

  print *, "sum=", total
  print *, "pointer=", pointed(1), ",", pointed(2)
  print *, "integer8=", wide
  print *, "sum8=", wide_total
  print *, "size8=", wide_size
  print *, "system_clock=", clock_count, ",", clock_rate, ",", clock_max
  print *, "stream=", roundtrip
  print *, "inquire=", exists
  deallocate(values)
  deallocate(wide_values)
  deallocate(pointed)
end program flang_wasm_runtime_smoke
