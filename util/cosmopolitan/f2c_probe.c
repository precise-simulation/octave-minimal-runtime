#include <math.h>
#include <stdio.h>

extern double cosmo_f2c_power_ (double *x);

int
main (void)
{
  double x = 4.0;
  const double expected = 128.0;
  double actual = cosmo_f2c_power_ (&x);

  if (fabs (actual - expected) > 1e-12)
    {
      fprintf (stderr, "f2c result mismatch: %.17g != %.17g\n",
               actual, expected);
      return 1;
    }

  puts ("COSMOPOLITAN_F2C=pass");
  return 0;
}
