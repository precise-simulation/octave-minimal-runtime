function result = cosmopolitan_extension_call (worker_path, value, operation)
  if (nargin < 2 || nargin > 3 || ! ischar (worker_path) || isempty (worker_path))
    error ("cosmopolitan_extension_call:arguments", ...
           "expected a worker executable path, one scalar value, and an optional operation");
  endif
  if (nargin < 3)
    operation = "ADD_ONE";
  endif
  if (! ischar (operation) || rows (operation) != 1
      || isempty (operation) || length (operation) > 31)
    error ("cosmopolitan_extension_call:operation", ...
           "operation must be a nonempty ASCII token of at most 31 characters");
  endif
  for k = 1:length (operation)
    ch = operation(k);
    if (! ((ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9')
           || ch == '_'))
      error ("cosmopolitan_extension_call:operation", ...
             "operation may contain only uppercase ASCII letters, digits, and underscores");
    endif
  endfor
  is_array_operation = (strcmp (operation, "ADD_ONE_ARRAY") || strcmp (operation, "TEST_BAD_ARRAY_RESPONSE"));
  if (! (isa (value, "double") || isa (value, "single"))
      || ! isreal (value) || isempty (value) || ! all (isfinite (value(:))))
    error ("cosmopolitan_extension_call:value", ...
           "RPC values must be finite real single or double data");
  endif
  if (is_array_operation && numel (value) > 8)
    error ("cosmopolitan_extension_call:array_size", ...
           "the first array RPC supports at most eight elements");
  elseif (! is_array_operation && ! isscalar (value))
    error ("cosmopolitan_extension_call:value", ...
           "this RPC operation requires a scalar input");
  endif

  [child_in, child_out, child_pid] = popen2 (worker_path, {"--rpc-worker"});
  if (child_pid < 0)
    error ("cosmopolitan_extension_call:popen2", ...
           "could not start the portable extension worker");
  endif

  child_reaped = false;
  unwind_protect
    [ready, child_reaped, child_status, wait_message] = ...
      l_read_line (child_out, 10, child_pid);
    if (child_reaped)
      error ("cosmopolitan_extension_call:child_exit", ...
             "worker exited before READY (status %d): %s", ...
             child_status, wait_message);
    endif
    l_expect (ready, "READY 1");
    if (is_array_operation)
      request = sprintf ("REQ 1 %s %d", operation, numel (value));
      for k = 1:numel (value)
        fragment = sprintf (" %.17g", value(k));
        request = [request, fragment];
      endfor
    else
      request = sprintf ("REQ 1 %s %.17g", operation, value);
    endif
    l_send (child_in, request);
    [response, child_reaped, child_status, wait_message] = ...
      l_read_line (child_out, 10, child_pid);
    if (child_reaped)
      error ("cosmopolitan_extension_call:child_exit", ...
             "worker exited before its result (status %d): %s", ...
             child_status, wait_message);
    endif
    prefix = "RES 1 ";
    if (length (response) <= length (prefix)
        || ! strncmp (response, prefix, length (prefix)))
      error ("cosmopolitan_extension_call:response", ...
             "worker returned an invalid response frame: %s", response);
    endif
    if (is_array_operation)
      values = l_parse_number_list (response(length (prefix) + 1:end));
      if (numel (values) != numel (value) + 1 || values(1) != numel (value)
          || ! all (isfinite (values(2:end))))
        error ("cosmopolitan_extension_call:response", ...
               "worker returned an invalid array response frame");
      endif
      result = reshape (values(2:end), size (value));
    else
      result = str2double (response(length (prefix) + 1:end));
      if (! isfinite (result))
        error ("cosmopolitan_extension_call:response", ...
               "worker returned a non-finite result");
      endif
    endif

    l_send (child_in, "EXIT 0");
    [bye, child_reaped, child_status, wait_message] = ...
      l_read_line (child_out, 10, child_pid);
    if (child_reaped)
      error ("cosmopolitan_extension_call:child_exit", ...
             "worker exited before BYE (status %d): %s", ...
             child_status, wait_message);
    endif
    l_expect (bye, "BYE 0");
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
  if (length (line) > 254)
    error ("cosmopolitan_extension_call:frame_size", ...
           "request frame exceeded the 254-byte protocol limit");
  endif
  status = fputs (fid, [line "\n"]);
  if (status < 0 || fflush (fid) != 0)
    error ("cosmopolitan_extension_call:write", ...
           "could not write an extension RPC frame");
  endif
endfunction

function [line, child_reaped, child_status, wait_message] = ...
  l_read_line (fid, timeout_seconds, child_pid)
  started = tic ();
  bytes = uint8 ([]);
  child_reaped = false;
  child_status = 0;
  wait_message = "";
  while (toc (started) < timeout_seconds)
    [byte, count] = fread (fid, 1, "uint8=>uint8");
    if (count == 1)
      if (byte == 0)
        error ("cosmopolitan_extension_call:protocol", ...
               "worker response contained an embedded NUL byte");
      endif
      if (byte < 32 && byte != 10 && byte != 13)
        error ("cosmopolitan_extension_call:protocol", ...
               "worker response contained an unexpected control byte");
      endif
      if (byte == 10)
        if (! isempty (bytes) && bytes(end) == 13)
          bytes(end) = [];
        endif
        if (numel (bytes) > 254)
          error ("cosmopolitan_extension_call:frame_size", ...
                 "worker response exceeded the 254-byte frame limit");
        endif
        if (any (bytes == 13))
          error ("cosmopolitan_extension_call:protocol", ...
                 "worker response contained an embedded carriage return");
        endif
        line = char (bytes);
        return;
      endif
      if (numel (bytes) >= 255)
        error ("cosmopolitan_extension_call:frame_size", ...
               "worker response exceeded the 254-byte frame limit");
      endif
      bytes(end + 1) = byte;
      continue;
    endif
    [waited_pid, child_status, wait_message] = ...
      waitpid (child_pid, WNOHANG ());
    if (waited_pid == child_pid)
      child_reaped = true;
      line = "";
      return;
    elseif (waited_pid < 0)
      error ("cosmopolitan_extension_call:waitpid", ...
             "waitpid failed while waiting for a worker frame: %s", ...
             wait_message);
    endif
    fclear (fid);
    l_spin_wait (0.001);
  endwhile
  error ("cosmopolitan_extension_call:timeout", ...
         "timed out waiting for an extension RPC frame");
endfunction

function values = l_parse_number_list (text)
  values = [];
  start = 1;
  text_length = length (text);
  while (start <= text_length)
    while (start <= text_length && text(start) == ' ')
      start += 1;
    endwhile
    if (start > text_length)
      break;
    endif
    stop = start;
    while (stop <= text_length && text(stop) != ' ')
      stop += 1;
    endwhile
    token = text(start:stop - 1);
    if (any (token < ' ') || any (token == char (127)))
      error ("cosmopolitan_extension_call:response", ...
             "worker array response contained a non-space separator");
    endif
    value = str2double (token);
    if (! isfinite (value))
      error ("cosmopolitan_extension_call:response", ...
             "worker array response contained an invalid numeric token");
    endif
    values(end + 1) = value;
    start = stop + 1;
  endwhile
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
