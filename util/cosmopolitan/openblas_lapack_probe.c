#include <math.h>
#include <stdio.h>

extern void dgesv_ (const int *n, const int *nrhs, double *a, const int *lda,
                    int *ipiv, double *b, const int *ldb, int *info);

int
main (void)
{
  const int n = 2;
  const int nrhs = 1;
  const int lda = 2;
  const int ldb = 2;
  int ipiv[2] = { 0, 0 };
  int info = -1;
  double a[4] = { 4.0, -1.0, -1.0, 4.0 };
  double b[2] = { 1.0, 2.0 };

  dgesv_ (&n, &nrhs, a, &lda, ipiv, b, &ldb, &info);
  if (info != 0)
    {
      fprintf (stderr, "dgesv failed with info=%d\n", info);
      return 1;
    }

  if (fabs (b[0] - 0.4) > 1e-12 || fabs (b[1] - 0.6) > 1e-12)
    {
      fprintf (stderr, "LAPACK solution mismatch: %.17g %.17g\n", b[0], b[1]);
      return 1;
    }

  puts ("COSMOPOLITAN_OPENBLAS_LAPACK=pass");
  return 0;
}
