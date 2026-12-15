#include <math.h>
#include <stdio.h>
#include <string.h>

extern int dsaupd_ (int *ido, const char *bmat, int *n, const char *which,
                    int *nev, double *tol, double *resid, int *ncv,
                    double *v, int *ldv, int *iparam, int *ipntr,
                    double *workd, double *workl, int *lworkl, int *info,
                    int bmat_len, int which_len);

extern int dseupd_ (int *rvec, const char *howmny, int *select, double *d,
                    double *z, int *ldz, double *sigma, const char *bmat,
                    int *n, const char *which, int *nev, double *tol,
                    double *resid, int *ncv, double *v, int *ldv,
                    int *iparam, int *ipntr, double *workd, double *workl,
                    int *lworkl, int *info, int howmny_len, int bmat_len,
                    int which_len);

int
main (void)
{
  const int n_value = 4;
  const double diagonal[4] = { 1.0, 2.0, 3.0, 4.0 };
  int ido = 0;
  int n = n_value;
  int nev = 1;
  int ncv = 3;
  int ldv = n_value;
  int iparam[11] = { 0 };
  int ipntr[14] = { 0 };
  int info = 0;
  int lworkl = ncv * (ncv + 8);
  double tol = 0.0;
  double resid[4] = { 0.0 };
  double v[12] = { 0.0 };
  double workd[12] = { 0.0 };
  double workl[33] = { 0.0 };

  iparam[0] = 1;
  iparam[2] = 300;
  iparam[6] = 1;

  for (;;)
    {
      dsaupd_ (&ido, "I", &n, "LM", &nev, &tol, resid, &ncv, v, &ldv,
               iparam, ipntr, workd, workl, &lworkl, &info, 1, 2);

      if (ido == -1 || ido == 1)
        {
          double *x = workd + ipntr[0] - 1;
          double *y = workd + ipntr[1] - 1;

          for (int i = 0; i < n_value; i++)
            y[i] = diagonal[i] * x[i];
        }
      else if (ido == 2)
        {
          double *x = workd + ipntr[0] - 1;
          double *y = workd + ipntr[1] - 1;
          memcpy (y, x, sizeof (double) * n_value);
        }
      else
        break;
    }

  if (info != 0)
    {
      fprintf (stderr, "dsaupd failed with info=%d\n", info);
      return 1;
    }

  int rvec = 1;
  int select[3] = { 0 };
  double d[3] = { 0.0 };
  double z[12] = { 0.0 };
  double sigma = 0.0;
  int extraction_info = 0;

  dseupd_ (&rvec, "A", select, d, z, &ldv, &sigma, "I", &n, "LM", &nev,
           &tol, resid, &ncv, v, &ldv, iparam, ipntr, workd, workl,
           &lworkl, &extraction_info, 1, 1, 2);

  if (extraction_info != 0)
    {
      fprintf (stderr, "dseupd failed with info=%d\n", extraction_info);
      return 1;
    }

  double residual = 0.0;
  for (int i = 0; i < n_value; i++)
    {
      double value = fabs (diagonal[i] * z[i] - d[0] * z[i]);
      if (value > residual)
        residual = value;
    }

  if (fabs (d[0] - 4.0) > 1e-10 || residual > 1e-10)
    {
      fprintf (stderr, "ARPACK result mismatch: lambda=%.17g residual=%.17g\n",
               d[0], residual);
      return 1;
    }

  puts ("COSMOPOLITAN_ARPACK=pass");
  return 0;
}
