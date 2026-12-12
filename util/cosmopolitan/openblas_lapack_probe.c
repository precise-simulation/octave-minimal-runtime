#include <math.h>
#include <stdio.h>

extern void dgesv_ (const int *n, const int *nrhs, double *a, const int *lda,
                    int *ipiv, double *b, const int *ldb, int *info);

typedef struct
{
  float r;
  float i;
} f2c_complex;

extern void cheev_ (char *jobz, char *uplo, int *n, f2c_complex *a,
                    int *lda, float *w, f2c_complex *work, int *lwork,
                    float *rwork, int *info);

extern int ilaenv_ (int *ispec, char *name, char *opts, int *n1, int *n2,
                    int *n3, int *n4, int name_len, int opts_len);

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

  {
    int ispec = 1;
    int one = 1;
    int minus_one = -1;
    char name[] = "CHETRD";
    char opts[] = "U";
    int block_size = ilaenv_ (&ispec, name, opts, &one, &minus_one,
                              &minus_one, &minus_one, 6, 1);
    if (block_size < 1)
      {
        fprintf (stderr, "ilaenv f2c character ABI mismatch: %d\n", block_size);
        return 1;
      }
  }

  {
    char jobz = 'N';
    char uplo = 'U';
    int one = 1;
    int lwork = 1;
    int cheev_info = -1;
    f2c_complex ca[1] = { { 2.0f, 0.0f } };
    f2c_complex work[1] = { { 0.0f, 0.0f } };
    float w[1] = { 0.0f };
    float rwork[1] = { 0.0f };

    cheev_ (&jobz, &uplo, &one, ca, &one, w, work, &lwork, rwork,
            &cheev_info);
    if (cheev_info != 0 || fabsf (w[0] - 2.0f) > 1e-6f)
      {
        fprintf (stderr, "cheev failed: info=%d eigenvalue=%.9g\n",
                 cheev_info, (double) w[0]);
        return 1;
      }
  }

  puts ("COSMOPOLITAN_OPENBLAS_LAPACK=pass");
  return 0;
}
