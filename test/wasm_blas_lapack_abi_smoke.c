#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

_Static_assert(sizeof(int32_t) == 4, "wasm32 BLAS integers must be 32-bit");
_Static_assert(sizeof(size_t) == 4, "Flang CHARACTER hidden lengths must be 32-bit");
_Static_assert(sizeof(void *) == 4, "qualification target must use wasm32 pointers");
_Static_assert(sizeof(long) == 4, "Emscripten long must be 32-bit");
_Static_assert(sizeof(unsigned long) == 4, "Emscripten unsigned long must be 32-bit");
_Static_assert(sizeof(intptr_t) == 4, "Emscripten intptr_t must be 32-bit");
_Static_assert(sizeof(ptrdiff_t) == 4, "Emscripten ptrdiff_t must be 32-bit");
_Static_assert(sizeof(uintmax_t) == 8, "Emscripten uintmax_t must be 64-bit");

extern int wasm_fortran_numerics(void);

/* Flang's wasm32 ABI appends size_t CHARACTER lengths at the end. */
extern void dgemv_(char *, int32_t *, int32_t *, double *, double *, int32_t *,
                   double *, int32_t *, double *, double *, int32_t *, size_t);
extern void dgesv_(int32_t *, int32_t *, double *, int32_t *, int32_t *,
                   double *, int32_t *, int32_t *);
extern void dsyev_(char *, char *, int32_t *, double *, int32_t *, double *,
                   double *, int32_t *, int32_t *, size_t, size_t);
extern void dpotrf_(char *, int32_t *, double *, int32_t *, int32_t *, size_t);

static int near(double actual, double expected) {
  return fabs(actual - expected) <= 1.0e-11;
}

int main(void) {
  int32_t n = 2, one = 1, lda = 2, info = -1, lwork = 32;
  double alpha = 1.0, beta = 0.0;
  double a[4] = {1.0, 3.0, 2.0, 4.0};
  double x[2] = {1.0, 1.0}, y[2] = {0.0, 0.0};
  char trans = 'N';
  dgemv_(&trans, &n, &n, &alpha, a, &lda, x, &one, &beta, y, &one, (size_t)1);
  if (!near(y[0], 3.0) || !near(y[1], 7.0)) return 10;
  puts("blas-dgemv-charlen=pass");

  {
    int32_t pivots[2] = {0, 0};
    double matrix[4] = {3.0, 1.0, 1.0, 2.0};
    double rhs[2] = {9.0, 8.0};
    dgesv_(&n, &one, matrix, &lda, pivots, rhs, &lda, &info);
    if (info != 0 || !near(rhs[0], 2.0) || !near(rhs[1], 3.0)) return 11;
  }
  puts("lapack-dgesv-int32=pass");

  {
    char jobz = 'N', uplo = 'U';
    double matrix[4] = {2.0, 1.0, 1.0, 2.0};
    double eigenvalues[2] = {0.0, 0.0}, work[32];
    dsyev_(&jobz, &uplo, &n, matrix, &lda, eigenvalues, work, &lwork,
           &info, (size_t)1, (size_t)1);
    if (info != 0 || !near(eigenvalues[0], 1.0) || !near(eigenvalues[1], 3.0)) return 12;
  }
  puts("lapack-dsyev-character-hidden-lengths=pass");

  {
    char uplo = 'L';
    double matrix[4] = {4.0, 2.0, 2.0, 3.0};
    dpotrf_(&uplo, &n, matrix, &lda, &info, (size_t)1);
    if (info != 0 || !near(matrix[0], 2.0) || !near(matrix[1], 1.0) ||
        !near(matrix[3], sqrt(2.0))) return 13;
  }
  puts("lapack-dpotrf-character-hidden-length=pass");

  {
    int fortran_status = wasm_fortran_numerics();
    if (fortran_status != 0) {
      printf("flang-fortran-to-fortran-numerics=fail status=%d\n", fortran_status);
      return 14;
    }
  }
  puts("flang-fortran-to-fortran-numerics=pass");
  puts("WASM32_BLAS_LAPACK_ABI=pass");
  return 0;
}
