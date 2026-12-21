#include <math.h>
#include <stdio.h>

#include "cholmod.h"

int
main (void)
{
  cholmod_common common;
  cholmod_sparse *a = NULL;
  cholmod_factor *factor = NULL;
  cholmod_dense *b = NULL;
  cholmod_dense *x = NULL;
  int failed = 1;

  cholmod_start (&common);

  // Symmetric positive-definite 2-by-2 matrix stored as upper triangle.
  a = cholmod_allocate_sparse (2, 2, 3, 1, 1, 1, CHOLMOD_REAL, &common);
  b = cholmod_allocate_dense (2, 1, 2, CHOLMOD_REAL, &common);
  if (a == NULL || b == NULL)
    goto cleanup;

  {
    int *ap = (int *) a->p;
    int *ai = (int *) a->i;
    double *ax = (double *) a->x;
    double *bx = (double *) b->x;

    ap[0] = 0;
    ap[1] = 1;
    ap[2] = 3;
    ai[0] = 0;
    ai[1] = 0;
    ai[2] = 1;
    ax[0] = 4.0;
    ax[1] = -1.0;
    ax[2] = 4.0;
    bx[0] = 1.0;
    bx[1] = 2.0;
  }

  factor = cholmod_analyze (a, &common);
  if (factor == NULL || ! cholmod_factorize (a, factor, &common))
    goto cleanup;

  x = cholmod_solve (CHOLMOD_A, factor, b, &common);
  if (x == NULL)
    goto cleanup;

  {
    double *xx = (double *) x->x;
    if (fabs (xx[0] - 0.4) > 1e-12 || fabs (xx[1] - 0.6) > 1e-12)
      {
        fprintf (stderr, "CHOLMOD solution mismatch: %.17g %.17g\n",
                 xx[0], xx[1]);
        goto cleanup;
      }
  }

  puts ("COSMOPOLITAN_CHOLMOD=pass");
  failed = 0;

cleanup:
  cholmod_free_dense (&x, &common);
  cholmod_free_dense (&b, &common);
  cholmod_free_factor (&factor, &common);
  cholmod_free_sparse (&a, &common);
  cholmod_finish (&common);
  return failed;
}
