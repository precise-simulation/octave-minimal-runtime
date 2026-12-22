extern int ape_exported_value (void);

int
probe_value (void)
{
  return ape_exported_value () + 1;
}
