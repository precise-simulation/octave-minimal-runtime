function result = cosmopolitan_extension_call (worker_path, value, operation)
  if (nargin < 2 || nargin > 3)
    error ("cosmopolitan_extension_call:arguments", ...
           "expected a worker executable path, a value, and an optional operation");
  endif
  if (nargin < 3)
    operation = "ADD_ONE";
  endif

  cosmopolitan_extension_session ("open", worker_path);
  unwind_protect
    result = cosmopolitan_extension_session ("call", value, operation);
  unwind_protect_cleanup
    cosmopolitan_extension_session ("close");
  end_unwind_protect
endfunction
