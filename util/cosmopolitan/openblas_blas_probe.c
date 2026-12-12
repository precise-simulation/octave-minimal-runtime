#include <math.h>
#include <stdio.h>

#include "cblas.h"

int
main (void)
{
  const double a[4] = { 1.0, 3.0, 2.0, 4.0 };
  const double b[4] = { 5.0, 7.0, 6.0, 8.0 };
  double c[4] = { 0.0, 0.0, 0.0, 0.0 };
  const double expected[4] = { 19.0, 43.0, 22.0, 50.0 };

  cblas_dgemm (CblasColMajor, CblasNoTrans, CblasNoTrans,
               2, 2, 2, 1.0, a, 2, b, 2, 0.0, c, 2);

  for (int i = 0; i < 4; i++)
    if (fabs (c[i] - expected[i]) > 1e-12)
      {
        fprintf (stderr, "BLAS mismatch at %d: %.17g != %.17g\n",
                 i, c[i], expected[i]);
        return 1;
      }

  puts ("COSMOPOLITAN_OPENBLAS_BLAS=pass");
  return 0;
}
