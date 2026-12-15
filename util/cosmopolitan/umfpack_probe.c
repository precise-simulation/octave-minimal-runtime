#include <math.h>
#include <stdio.h>

#include "umfpack.h"

int
main (void)
{
  const int ap[3] = { 0, 2, 4 };
  const int ai[4] = { 0, 1, 0, 1 };
  const double ax[4] = { 4.0, -1.0, -1.0, 4.0 };
  const double b[2] = { 1.0, 2.0 };
  double x[2] = { 0.0, 0.0 };
  void *symbolic = NULL;
  void *numeric = NULL;

  int status = umfpack_di_symbolic (2, 2, ap, ai, ax, &symbolic, NULL, NULL);
  if (status != UMFPACK_OK)
    {
      fprintf (stderr, "umfpack_di_symbolic failed: %d\n", status);
      return 1;
    }

  status = umfpack_di_numeric (ap, ai, ax, symbolic, &numeric, NULL, NULL);
  umfpack_di_free_symbolic (&symbolic);
  if (status != UMFPACK_OK)
    {
      fprintf (stderr, "umfpack_di_numeric failed: %d\n", status);
      return 1;
    }

  status = umfpack_di_solve (UMFPACK_A, ap, ai, ax, x, b, numeric, NULL, NULL);
  umfpack_di_free_numeric (&numeric);
  if (status != UMFPACK_OK)
    {
      fprintf (stderr, "umfpack_di_solve failed: %d\n", status);
      return 1;
    }

  if (fabs (x[0] - 0.4) > 1e-12 || fabs (x[1] - 0.6) > 1e-12)
    {
      fprintf (stderr, "UMFPACK solution mismatch: %.17g %.17g\n", x[0], x[1]);
      return 1;
    }

  puts ("COSMOPOLITAN_UMFPACK=pass");
  return 0;
}
