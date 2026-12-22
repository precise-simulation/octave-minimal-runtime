function result = cosmopolitan_extension_call (worker_path, value)
  if (nargin != 2 || ! ischar (worker_path) || isempty (worker_path))
    error ("cosmopolitan_extension_call:arguments", ...
           "expected a worker executable path and one real scalar value");
  endif
  if (! isnumeric (value) || ! isscalar (value) || ! isreal (value)
      || ! isfinite (value))
    error ("cosmopolitan_extension_call:value", ...
           "the first RPC prototype accepts one finite real numeric scalar");
  endif

  [child_in, child_out, child_pid] = popen2 (worker_path, {});
  if (child_pid < 0)
    error ("cosmopolitan_extension_call:popen2", ...
           "could not start the portable extension worker");
  endif

  child_reaped = false;
  unwind_protect
    l_expect (l_read_line (child_out, 10), "READY 1");
    l_send (child_in, sprintf ("REQ 1 ADD_ONE %.17g", value));
    response = l_read_line (child_out, 10);
    prefix = "RES 1 ";
    if (length (response) <= length (prefix)
        || strncmp (response, prefix, length (prefix)) != 0)
      error ("cosmopolitan_extension_call:response", ...
             "worker returned an invalid response frame: %s", response);
    endif
    result = str2double (response(length (prefix) + 1:end));
    if (! isfinite (result))
      error ("cosmopolitan_extension_call:response", ...
             "worker returned a non-finite result");
    endif

    l_send (child_in, "EXIT 0");
    l_expect (l_read_line (child_out, 10), "BYE 0");
    [child_reaped, child_status, wait_message] = l_wait_child (child_pid, 5);
    if (! child_reaped)
      error ("cosmopolitan_extension_call:waitpid", ...
             "worker did not exit: %s", wait_message);
    endif
    if (! WIFEXITED (child_status) || WEXITSTATUS (child_status) != 0)
      error ("cosmopolitan_extension_call:child_status", ...
             "worker did not exit normally with status 0");
    endif
    l_expect_eof (child_out);
  unwind_protect_cleanup
    l_safe_close (child_in);
    l_safe_close (child_out);
    if (! child_reaped)
      l_stop_child (child_pid);
    endif
  end_unwind_protect
endfunction

function l_send (fid, line)
  status = fputs (fid, [line "\n"]);
  if (status < 0 || fflush (fid) != 0)
    error ("cosmopolitan_extension_call:write", ...
           "could not write an extension RPC frame");
  endif
endfunction

function line = l_read_line (fid, timeout_seconds)
  started = tic ();
  bytes = uint8 ([]);
  while (toc (started) < timeout_seconds)
    [byte, count] = fread (fid, 1, "uint8=>uint8");
    if (count == 1)
      if (byte == 10)
        line = char (bytes);
        return;
      endif
      if (byte != 13)
        bytes(end + 1) = byte;
      endif
      continue;
    endif
    fclear (fid);
    l_spin_wait (0.001);
  endwhile
  error ("cosmopolitan_extension_call:timeout", ...
         "timed out waiting for an extension RPC frame");
endfunction

function l_expect (actual, expected)
  if (! strcmp (actual, expected))
    error ("cosmopolitan_extension_call:protocol", ...
           "expected frame '%s', got '%s'", expected, actual);
  endif
endfunction

function l_expect_eof (fid)
  [~, count] = fread (fid, 1, "uint8=>uint8");
  if (count != 0 || ! feof (fid))
    error ("cosmopolitan_extension_call:eof", ...
           "worker exit was not observed as EOF");
  endif
endfunction

function l_safe_close (fid)
  if (fid < 0)
    return;
  endif
  try
    fclose (fid);
  catch
  end_try_catch
endfunction

function [reaped, child_status, wait_message] = l_wait_child (child_pid, timeout_seconds)
  reaped = false;
  child_status = 0;
  wait_message = "";
  started = tic ();
  while (toc (started) < timeout_seconds)
    [waited_pid, child_status, wait_message] = waitpid (child_pid, WNOHANG ());
    if (waited_pid == child_pid)
      reaped = true;
      return;
    elseif (waited_pid < 0)
      return;
    endif
    l_spin_wait (0.001);
  endwhile
endfunction

function l_spin_wait (seconds)
  started = tic ();
  while (toc (started) < seconds)
  endwhile
endfunction

function l_stop_child (child_pid)
  [reaped, ~, ~] = l_wait_child (child_pid, 1);
  if (reaped)
    return;
  endif
  signals = SIG ();
  if (isfield (signals, "TERM"))
    kill (child_pid, signals.TERM);
    [reaped, ~, ~] = l_wait_child (child_pid, 1);
    if (reaped)
      return;
    endif
  endif
  if (isfield (signals, "KILL"))
    kill (child_pid, signals.KILL);
    [reaped, ~, ~] = l_wait_child (child_pid, 1);
  endif
  if (! reaped)
    error ("cosmopolitan_extension_call:cleanup", ...
           "extension worker could not be terminated and reaped");
  endif
endfunction
