#include <dlfcn.h>
#include <stdio.h>

__attribute__ ((visibility ("default")))
int
ape_exported_value (void)
{
  return 40;
}

int
main (int argc, char **argv)
{
  if (argc != 2)
    return 64;

  int (*volatile exported_function) (void) = ape_exported_value;
  if (exported_function () != 40)
    return 65;

  void *handle = cosmo_dlopen (argv[1], RTLD_NOW | RTLD_LOCAL);
  if (! handle)
    {
      printf ("COSMO_DLOPEN_PROBE:load-failed:%s\n", cosmo_dlerror ());
      return 2;
    }

  void *symbol = cosmo_dlsym (handle, "probe_value");
  if (! symbol)
    {
      printf ("COSMO_DLOPEN_PROBE:symbol-failed:%s\n", cosmo_dlerror ());
      cosmo_dlclose (handle);
      return 3;
    }

  int (*probe_value) (void) = cosmo_dltramp (symbol);
  printf ("COSMO_DLOPEN_PROBE:value=%d\n", probe_value ());
  cosmo_dlclose (handle);
  return 0;
}
