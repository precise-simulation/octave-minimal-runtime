function cosmopolitan_extension_rpc ()
  worker = fullfile (pwd (), "cosmopolitan-extension-worker.com");
  if (exist (worker, "file") != 2)
    error ("cosmopolitan_extension_rpc:worker", ...
           "portable extension worker is missing: %s", worker);
  endif

  result = cosmopolitan_extension_call (worker, 41);
  if (result != 42)
    error ("cosmopolitan_extension_rpc:result", ...
           "expected worker result 42, got %.17g", result);
  endif

  rejected_invalid_value = false;
  try
    cosmopolitan_extension_call (worker, NaN);
  catch err
    rejected_invalid_value = strcmp (err.identifier, ...
                                     "cosmopolitan_extension_call:value");
  end_try_catch
  if (! rejected_invalid_value)
    error ("cosmopolitan_extension_rpc:validation", ...
           "public RPC entry point did not reject NaN input");
  endif

  disp ("COSMOPOLITAN_EXTENSION_RPC:worker=pass");
endfunction
