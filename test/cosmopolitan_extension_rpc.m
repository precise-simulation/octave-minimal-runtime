function cosmopolitan_extension_rpc ()
  worker = [pwd(), '/cosmopolitan-extension-worker.com'];
  if (exist (worker, "file") != 2)
    error ("cosmopolitan_extension_rpc:worker", ...
           "portable extension worker is missing: %s", worker);
  endif

  result = cosmopolitan_extension_call (worker, 41);
  if (result != 42)
    error ("cosmopolitan_extension_rpc:result", ...
           "expected worker result 42, got %.17g", result);
  endif

  result = cosmopolitan_extension_call (worker, single (41));
  if (result != 42)
    error ("cosmopolitan_extension_rpc:single", ...
           "single input did not preserve the scalar RPC result");
  endif

  matrix = [1, 2, 3; 4, 5, 6];
  result = cosmopolitan_extension_call (worker, matrix, "ADD_ONE_ARRAY");
  if (any (size (result) != size (matrix))
      || ! all (result(:) == matrix(:) + 1))
    error ("cosmopolitan_extension_rpc:array", ...
           "worker did not preserve matrix shape and element order");
  endif

  subnormal = realmin * eps;
  result = cosmopolitan_extension_call (worker, subnormal, "IDENTITY");
  if (result != subnormal)
    error ("cosmopolitan_extension_rpc:subnormal", ...
           "smallest subnormal input was not accepted consistently");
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

  rejected_integer = false;
  try
    cosmopolitan_extension_call (worker, ...
      uint64 (9007199254740992) + uint64 (1));
  catch err
    rejected_integer = strcmp (err.identifier, ...
                               "cosmopolitan_extension_call:value");
  end_try_catch
  if (! rejected_integer)
    error ("cosmopolitan_extension_rpc:integer", ...
           "RPC did not reject integer input that cannot be represented exactly as binary64");
  endif

  rejected_large_array = false;
  try
    cosmopolitan_extension_call (worker, ones (3, 3), "ADD_ONE_ARRAY");
  catch err
    rejected_large_array = strcmp (err.identifier, ...
                                   "cosmopolitan_extension_call:array_size");
  end_try_catch
  if (! rejected_large_array)
    error ("cosmopolitan_extension_rpc:array_size", ...
           "RPC wrapper accepted more than eight array elements");
  endif

  rejected_unknown_operation = false;
  try
    cosmopolitan_extension_call (worker, 41, "NOT_A_REAL_OPERATION");
  catch err
    rejected_unknown_operation = strcmp (err.identifier, ...
                                         "cosmopolitan_extension_call:response");
  end_try_catch
  if (! rejected_unknown_operation)
    error ("cosmopolitan_extension_rpc:operation", ...
           "worker unknown-operation response was not rejected");
  endif

  rejected_injected_operation = false;
  try
    cosmopolitan_extension_call (worker, 41, sprintf ("ADD_ONE\nEXIT 0"));
  catch err
    rejected_injected_operation = strcmp (err.identifier, ...
                                          "cosmopolitan_extension_call:operation");
  end_try_catch
  if (! rejected_injected_operation)
    error ("cosmopolitan_extension_rpc:operation", ...
           "RPC wrapper accepted a line-injected operation token");
  endif

  rejected_long_operation = false;
  try
    cosmopolitan_extension_call (worker, 41, ...
      'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
  catch err
    rejected_long_operation = strcmp (err.identifier, ...
                                      "cosmopolitan_extension_call:operation");
  end_try_catch
  if (! rejected_long_operation)
    error ("cosmopolitan_extension_rpc:operation", ...
           "RPC wrapper accepted an operation token longer than 31 bytes");
  endif

  rejected_oversized_frame = false;
  try
    cosmopolitan_extension_call (worker, 0, "TEST_OVERSIZED_FRAME");
  catch err
    rejected_oversized_frame = strcmp (err.identifier, ...
                                       "cosmopolitan_extension_call:frame_size");
  end_try_catch
  if (! rejected_oversized_frame)
    error ("cosmopolitan_extension_rpc:frame_size", ...
           "RPC wrapper did not reject an oversized worker response");
  endif

  rejected_embedded_cr = false;
  try
    cosmopolitan_extension_call (worker, 41, "TEST_EMBEDDED_CR");
  catch err
    rejected_embedded_cr = strcmp (err.identifier, ...
                                   "cosmopolitan_extension_call:protocol");
  end_try_catch
  if (! rejected_embedded_cr)
    error ("cosmopolitan_extension_rpc:protocol", ...
           "RPC wrapper accepted an embedded carriage return in a response");
  endif

  result = cosmopolitan_extension_call (worker, 41, "TEST_CRLF_RESPONSE");
  if (result != 42)
    error ("cosmopolitan_extension_rpc:protocol", ...
           "RPC wrapper did not accept a valid CRLF response frame");
  endif

  rejected_embedded_nul = false;
  try
    cosmopolitan_extension_call (worker, 41, "TEST_EMBEDDED_NUL");
  catch err
    rejected_embedded_nul = strcmp (err.identifier, ...
                                    "cosmopolitan_extension_call:protocol");
  end_try_catch
  if (! rejected_embedded_nul)
    error ("cosmopolitan_extension_rpc:protocol", ...
           "RPC wrapper accepted an embedded NUL byte in a response");
  endif

  rejected_bad_array_response = false;
  try
    cosmopolitan_extension_call (worker, [1, 2], "TEST_BAD_ARRAY_RESPONSE");
  catch err
    rejected_bad_array_response = strcmp (err.identifier, ...
                                          "cosmopolitan_extension_call:response");
  end_try_catch
  if (! rejected_bad_array_response)
    error ("cosmopolitan_extension_rpc:response", ...
           "RPC wrapper accepted trailing junk in an array response");
  endif

  detected_early_exit = false;
  try
    cosmopolitan_extension_call (worker, 41, "TEST_EXIT_BEFORE_RESPONSE");
  catch err
    detected_early_exit = strcmp (err.identifier, ...
                                  "cosmopolitan_extension_call:child_exit");
  end_try_catch
  if (! detected_early_exit)
    error ("cosmopolitan_extension_rpc:child_exit", ...
           "RPC wrapper did not detect a worker that exited before its response");
  endif

  disp ("COSMOPOLITAN_EXTENSION_RPC:worker=pass");
endfunction
