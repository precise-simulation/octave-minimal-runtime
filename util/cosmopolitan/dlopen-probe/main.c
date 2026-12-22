#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

__attribute__ ((visibility ("default")))
int
ape_exported_value (void)
{
  return 40;
}

int
main (int argc, char **argv)
{
  if (argc != 3)
    return 64;

  int (*volatile exported_function) (void) = ape_exported_value;
  if (exported_function () != 40)
    return 65;

  int mode = RTLD_NOW | RTLD_LOCAL;
  if (! strcmp (argv[2], "lazy-call"))
    mode = RTLD_LAZY | RTLD_LOCAL;

  fprintf (stderr, "COSMO_DLOPEN_PROBE:load-begin\n");
  fflush (stderr);
  void *handle = cosmo_dlopen (argv[1], mode);
  if (! handle)
    {
      const char *message = cosmo_dlerror ();
      fprintf (stderr, "COSMO_DLOPEN_PROBE:load-failed:%s\n",
               message ? message : "(no loader diagnostic)");
      return 2;
    }

  fprintf (stderr, "COSMO_DLOPEN_PROBE:load-succeeded\n");
  if (! strcmp (argv[2], "load-only"))
    {
      cosmo_dlclose (handle);
      return 0;
    }

  void *symbol = cosmo_dlsym (handle, "probe_value");
  if (! symbol)
    {
      const char *message = cosmo_dlerror ();
      fprintf (stderr, "COSMO_DLOPEN_PROBE:symbol-failed:%s\n",
               message ? message : "(no loader diagnostic)");
      cosmo_dlclose (handle);
      return 3;
    }

  fprintf (stderr, "COSMO_DLOPEN_PROBE:symbol-resolved\n");
  fflush (stderr);
  int (*probe_value) (void) = cosmo_dltramp (symbol);
  fprintf (stderr, "COSMO_DLOPEN_PROBE:call-begin\n");
  fflush (stderr);
  printf ("COSMO_DLOPEN_PROBE:value=%d\n", probe_value ());
  cosmo_dlclose (handle);
  return 0;
}
