function result = cosmopolitan_extension_session (action, varargin)
  persistent session;
  if (isempty (session))
    session = l_empty_session ();
  endif
  if (! ischar (action) || rows (action) != 1)
    error ("cosmopolitan_extension_session:action", ...
           "session action must be a character row vector");
  endif

  switch (action)
    case "open"
      if (numel (varargin) != 1 || ! ischar (varargin{1})
          || rows (varargin{1}) != 1 || isempty (varargin{1}))
        error ("cosmopolitan_extension_session:arguments", ...
               "open requires one worker executable path");
      endif
      if (session.is_open)
        error ("cosmopolitan_extension_session:state", ...
               "an extension worker session is already open");
      endif

      [child_in, child_out, child_pid] = ...
        popen2 (varargin{1}, {"--rpc-worker"});
      if (child_pid < 0)
        l_safe_close (child_in);
        l_safe_close (child_out);
        error ("cosmopolitan_extension_session:popen2", ...
               "could not start the portable extension worker");
      endif

      session = struct ("is_open", true, "child_in", child_in, ...
                        "child_out", child_out, "child_pid", child_pid, ...
                        "next_request_id", 1, "child_reaped", false);
      try
        [ready, child_reaped, child_status, wait_message] = ...
          l_read_line (session.child_out, 10, session.child_pid);
        if (child_reaped)
          session.child_reaped = true;
          error ("cosmopolitan_extension_session:child_exit", ...
                 "worker exited before READY (status %d): %s", ...
                 child_status, wait_message);
        endif
        l_expect (ready, "READY 1");
      catch err
        l_abort_session (session);
        session = l_empty_session ();
        rethrow (err);
      end_try_catch
      result = child_pid;

    case "call"
      if (! session.is_open)
        error ("cosmopolitan_extension_session:state", ...
               "no extension worker session is open");
      endif
      if (numel (varargin) < 1 || numel (varargin) > 2)
        error ("cosmopolitan_extension_session:arguments", ...
               "call requires a value and an optional operation");
      endif
      value = varargin{1};
      if (numel (varargin) < 2)
        operation = "ADD_ONE";
      else
        operation = varargin{2};
      endif
      is_array_operation = l_validate_call (value, operation);

      request_id = session.next_request_id;
      if (request_id > 2147483647)
        error ("cosmopolitan_extension_session:request_id", ...
               "extension worker request ID space is exhausted");
      endif
      session.next_request_id += 1;

      try
        if (is_array_operation)
          request = sprintf ("REQ %d %s %d", request_id, operation, numel (value));
          for k = 1:numel (value)
            fragment = sprintf (" %.17g", value(k));
            request = [request, fragment];
          endfor
        else
          request = sprintf ("REQ %d %s %.17g", request_id, operation, value);
        endif
        l_send (session.child_in, request);
        [response, child_reaped, child_status, wait_message] = ...
          l_read_line (session.child_out, 10, session.child_pid);
        if (child_reaped)
          session.child_reaped = true;
          error ("cosmopolitan_extension_call:child_exit", ...
                 "worker exited before its result (status %d): %s", ...
                 child_status, wait_message);
        endif

        error_prefix = sprintf ("ERR %d ", request_id);
        if (length (response) > length (error_prefix)
            && strncmp (response, error_prefix, length (error_prefix)))
          error_code = response(length (error_prefix) + 1:end);
          l_validate_token (error_code, "cosmopolitan_extension_call:response");
          error ("cosmopolitan_extension_call:worker_error", ...
                 "worker returned error code: %s", error_code);
        endif

        prefix = sprintf ("RES %d ", request_id);
        if (length (response) <= length (prefix)
            || ! strncmp (response, prefix, length (prefix)))
          error ("cosmopolitan_extension_call:response", ...
                 "worker returned an invalid response frame: %s", response);
        endif
        if (is_array_operation)
          values = l_parse_number_list (response(length (prefix) + 1:end));
          if (numel (values) != numel (value) + 1
              || values(1) != numel (value)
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
      catch err
        if (strcmp (err.identifier, "cosmopolitan_extension_call:worker_error"))
          rethrow (err);
        endif
        l_abort_session (session);
        session = l_empty_session ();
        rethrow (err);
      end_try_catch

    case "close"
      if (numel (varargin) != 0)
        error ("cosmopolitan_extension_session:arguments", ...
               "close takes no arguments");
      endif
      if (! session.is_open)
        result = false;
        return;
      endif
      try
        l_send (session.child_in, "EXIT 0");
        [bye, child_reaped, child_status, wait_message] = ...
          l_read_line (session.child_out, 10, session.child_pid);
        if (child_reaped)
          session.child_reaped = true;
          error ("cosmopolitan_extension_call:child_exit", ...
                 "worker exited before BYE (status %d): %s", ...
                 child_status, wait_message);
        endif
        l_expect (bye, "BYE 0");
        [child_reaped, child_status, wait_message] = ...
          l_wait_child (session.child_pid, 5);
        if (! child_reaped)
          error ("cosmopolitan_extension_call:waitpid", ...
                 "worker did not exit: %s", wait_message);
        endif
        session.child_reaped = true;
        if (! WIFEXITED (child_status) || WEXITSTATUS (child_status) != 0)
          error ("cosmopolitan_extension_call:child_status", ...
                 "worker did not exit normally with status 0");
        endif
        l_expect_eof (session.child_out);
        l_safe_close (session.child_in);
        l_safe_close (session.child_out);
        session = l_empty_session ();
        result = true;
      catch err
        l_abort_session (session);
        session = l_empty_session ();
        rethrow (err);
      end_try_catch

    case "pid"
      if (numel (varargin) != 0)
        error ("cosmopolitan_extension_session:arguments", ...
               "pid takes no arguments");
      endif
      if (session.is_open)
        result = session.child_pid;
      else
        result = -1;
      endif

    otherwise
      error ("cosmopolitan_extension_session:action", ...
             "unknown extension session action: %s", action);
  endswitch
endfunction

function session = l_empty_session ()
  session = struct ("is_open", false, "child_in", -1, "child_out", -1, ...
                    "child_pid", -1, "next_request_id", 1, ...
                    "child_reaped", false);
endfunction

function is_array_operation = l_validate_call (value, operation)
  l_validate_token (operation, "cosmopolitan_extension_call:operation");

  is_array_operation = (strcmp (operation, "ADD_ONE_ARRAY") ...
                        || strcmp (operation, "MATRIX_SQUARE_2X2") ...
                        || strcmp (operation, "TEST_BAD_ARRAY_RESPONSE"));
  if (! (isa (value, "double") || isa (value, "single"))
      || ! isreal (value) || isempty (value) || ! all (isfinite (value(:))))
    error ("cosmopolitan_extension_call:value", ...
           "RPC values must be finite real single or double data");
  endif
  if (is_array_operation && numel (value) > 8)
    error ("cosmopolitan_extension_call:array_size", ...
           "array RPC operations support at most eight elements");
  elseif (! is_array_operation && ! isscalar (value))
    error ("cosmopolitan_extension_call:value", ...
           "this RPC operation requires a scalar input");
  endif
endfunction

function l_validate_token (token, error_identifier)
  if (! ischar (token) || rows (token) != 1
      || isempty (token) || length (token) > 31)
    error (error_identifier, ...
           "protocol token must be a nonempty ASCII token of at most 31 characters");
  endif
  for k = 1:length (token)
    ch = token(k);
    if (! ((ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9')
           || ch == '_'))
      error (error_identifier, ...
             "protocol token may contain only uppercase ASCII letters, digits, and underscores");
    endif
  endfor
endfunction

function l_abort_session (session)
  l_safe_close (session.child_in);
  l_safe_close (session.child_out);
  if (session.is_open && ! session.child_reaped)
    l_stop_child (session.child_pid);
  endif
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
