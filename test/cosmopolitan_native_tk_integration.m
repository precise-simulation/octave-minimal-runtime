function cosmopolitan_native_tk_integration ()
  host = getenv ("COSMOPOLITAN_NATIVE_TK_HOST");
  script = getenv ("COSMOPOLITAN_NATIVE_TK_SCRIPT");

  if (isempty (host) || isempty (script))
    error ("cosmopolitan_native_tk_integration:environment", ...
           "native Tcl/Tk host and companion script must be provided");
  endif

  [child_in, child_out, child_pid] = popen2 (host, {script});
  if (child_pid < 0)
    error ("cosmopolitan_native_tk_integration:popen2", ...
           "could not start the native Tcl/Tk companion");
  endif

  child_reaped = false;
  unwind_protect
    ready = l_read_line (child_out, 15);
    reported_pid = sscanf (ready, "READY %d", 1);
    if (isempty (reported_pid) || reported_pid != child_pid)
      error ("cosmopolitan_native_tk_integration:ready", ...
             "native companion reported an unexpected child identity: %s", ready);
    endif
    if (isempty (strfind (ready, " ")))
      error ("cosmopolitan_native_tk_integration:ready", ...
             "native companion did not report Tcl/Tk versions");
    endif

    l_send (child_in, "PING");
    l_expect (l_read_line (child_out, 10), sprintf ("PONG %d", child_pid));

    l_send (child_in, "TK_BEGIN");
    l_expect (l_read_line (child_out, 10), sprintf ("TK_BEGIN_OK %d", child_pid));

    l_send (child_in, "TK_UPDATE");
    l_expect (l_read_line (child_out, 10), sprintf ("TK_UPDATE_OK %d", child_pid));

    l_send (child_in, "CALLBACK");
    l_expect (l_read_line (child_out, 10), "CALL 7 ping");
    l_send (child_in, "CALLRES 7 pong");
    l_expect (l_read_line (child_out, 10), sprintf ("CALLBACK_OK %d", child_pid));

    l_send (child_in, "TK_MODAL");
    l_expect (l_read_line (child_out, 10), sprintf ("TK_MODAL_OK %d", child_pid));

    l_send (child_in, "TK_END");
    l_expect (l_read_line (child_out, 10), sprintf ("TK_END_OK %d", child_pid));

    l_send (child_in, "QUIT");
    l_expect (l_read_line (child_out, 10), sprintf ("BYE %d", child_pid));
    [child_reaped, child_status, wait_message] = l_wait_child (child_pid, 10);
    if (! child_reaped)
      error ("cosmopolitan_native_tk_integration:waitpid", ...
             "native companion did not exit: %s", wait_message);
    endif
    if (! WIFEXITED (child_status) || WEXITSTATUS (child_status) != 0)
      error ("cosmopolitan_native_tk_integration:child_status", ...
             "native companion did not exit normally with status 0");
    endif
    l_expect_eof (child_out);
  unwind_protect_cleanup
    l_safe_close (child_in);
    l_safe_close (child_out);
    if (! child_reaped)
      l_stop_child (child_pid);
    endif
  end_unwind_protect

  disp ("COSMOPOLITAN_NATIVE_COMPANION_TK=pass");
endfunction

function l_send (fid, line)
  status = fputs (fid, [line "\n"]);
  if (status < 0 || fflush (fid) != 0)
    error ("cosmopolitan_native_tk_integration:write", ...
           "could not write a companion frame");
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
  error ("cosmopolitan_native_tk_integration:timeout", ...
         "timed out waiting for a companion frame");
endfunction

function l_expect (actual, expected)
  if (! strcmp (actual, expected))
    error ("cosmopolitan_native_tk_integration:protocol", ...
           "expected companion frame '%s', got '%s'", expected, actual);
  endif
endfunction

function l_expect_eof (fid)
  [~, count] = fread (fid, 1, "uint8=>uint8");
  if (count != 0 || ! feof (fid))
    error ("cosmopolitan_native_tk_integration:eof", ...
           "native companion exit was not observed as EOF");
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
  endif
  if (! reaped && isfield (signals, "KILL"))
    kill (child_pid, signals.KILL);
    [reaped, ~, ~] = l_wait_child (child_pid, 1);
  endif
  if (! reaped)
    error ("cosmopolitan_native_tk_integration:cleanup", ...
           "native companion could not be terminated and reaped");
  endif
endfunction
