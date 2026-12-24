! Fortran-to-Fortran calls through the wasm32 reference BLAS/LAPACK ABI.
! The companion C test independently verifies the C-to-Fortran hidden lengths.
integer(c_int) function wasm_fortran_numerics() bind(C, name="wasm_fortran_numerics") result(status)
  use iso_c_binding
  implicit none
  integer :: n, nrhs, lda, inc, info, lwork, pivots(2)
  real(c_double) :: a(2,2), x(2), y(2), b(2,2), rhs(2,1)
  real(c_double) :: eig_a(2,2), eigenvalues(2), work(32)

  status = 101_c_int
  if (storage_size(n) /= 32 .or. storage_size(0_c_int) /= 32 .or. &
      storage_size(0_c_size_t) /= 32) return
  n = 2
  nrhs = 1
  lda = 2
  inc = 1

  ! BLAS DGEMV: [1 2; 3 4] * [1; 1] = [3; 7].
  a(:,1) = [1.0_c_double, 3.0_c_double]
  a(:,2) = [2.0_c_double, 4.0_c_double]
  x = 1.0_c_double
  y = 0.0_c_double
  call dgemv('N', n, n, 1.0_c_double, a, lda, x, inc, &
             0.0_c_double, y, inc)
  status = 102_c_int
  if (maxval(abs(y - [3.0_c_double, 7.0_c_double])) > 1.0e-12_c_double) return

  ! LAPACK DGESV: solve [3 1; 1 2] * x = [9; 8], x = [2; 3].
  b(:,1) = [3.0_c_double, 1.0_c_double]
  b(:,2) = [1.0_c_double, 2.0_c_double]
  rhs(:,1) = [9.0_c_double, 8.0_c_double]
  call dgesv(n, nrhs, b, lda, pivots, rhs, lda, info)
  status = 103_c_int
  if (info /= 0 .or. &
      maxval(abs(rhs(:,1) - [2.0_c_double, 3.0_c_double])) > 1.0e-12_c_double) return

  ! LAPACK DSYEV exercises two CHARACTER arguments and their hidden lengths.
  eig_a(:,1) = [2.0_c_double, 1.0_c_double]
  eig_a(:,2) = [1.0_c_double, 2.0_c_double]
  lwork = size(work)
  call dsyev('N', 'U', n, eig_a, lda, eigenvalues, work, lwork, info)
  status = 104_c_int
  if (info /= 0 .or. &
      maxval(abs(eigenvalues - [1.0_c_double, 3.0_c_double])) > 1.0e-12_c_double) return

  status = 0_c_int
end function wasm_fortran_numerics
