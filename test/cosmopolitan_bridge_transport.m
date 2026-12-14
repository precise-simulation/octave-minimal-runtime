function cosmopolitan_bridge_transport (mode)
  if (nargin < 1)
    mode = "parent";
  endif

  if (strcmp (mode, "child"))
    l_child ();
    return;
  elseif (! strcmp (mode, "parent"))
    error ("cosmopolitan_bridge_transport:mode", "unknown transport probe mode");
  endif

  executable = program_invocation_name ();
  if (isempty (executable))
    error ("cosmopolitan_bridge_transport:executable", ...
           "Octave did not report its invocation path");
  endif

  % The qualified APE runs with --no-init-path, so keep this probe restricted
  % to built-ins.  popen2 inherits the parent's working directory, which is the
  % artifact directory containing this script.
  child_eval = "addpath(pwd); cosmopolitan_bridge_transport('child')";
  child_args = {"--quiet", "--no-history", "--no-init-file", ...
                "--no-site-file", "--no-init-path", "--eval", child_eval};

  [child_in, child_out, child_pid] = popen2 (executable, child_args);
  if (child_pid < 0)
    error ("cosmopolitan_bridge_transport:popen2", ...
           "popen2 could not start the probe child");
  endif

  protocol_error_seen = false;
  eof_seen = false;
  child_reaped = false;
  unwind_protect
    l_expect (l_read_line (child_out, 10), "READY 1");

    l_send (child_in, "REQ 1 alpha");
    l_expect (l_read_line (child_out, 10), "RES 1 alpha");

    l_send (child_in, "REQ 2 callback");
    l_expect (l_read_line (child_out, 10), "CALL 7 ping");
    l_send (child_in, "CALLRES 7 pong");
    l_expect (l_read_line (child_out, 10), "RES 2 callback-ok");

    l_send (child_in, "REQ 3 malformed");
    malformed = l_read_line (child_out, 10);
    try
      l_expect (malformed, "RES 3 impossible");
    catch err
      protocol_error_seen = strcmp (err.identifier, ...
                                    "cosmopolitan_bridge_transport:protocol");
    end_try_catch
    if (! protocol_error_seen)
      error ("cosmopolitan_bridge_transport:protocol", ...
             "malformed child frame was not rejected");
    endif

    l_send (child_in, "EXIT 0");
    try
      l_read_line (child_out, 10);
    catch err
      eof_seen = strcmp (err.identifier, "cosmopolitan_bridge_transport:eof");
    end_try_catch
    if (! eof_seen)
      error ("cosmopolitan_bridge_transport:eof", ...
             "child exit was not observed as EOF");
    endif

    [child_reaped, child_status, wait_message] = l_wait_child (child_pid, 5);
    if (! child_reaped)
      error ("cosmopolitan_bridge_transport:waitpid", ...
             "probe child did not exit after EOF: %s", wait_message);
    endif
    if (! WIFEXITED (child_status) || WEXITSTATUS (child_status) != 0)
      error ("cosmopolitan_bridge_transport:child_status", ...
             "probe child did not exit normally with status 0");
    endif
  unwind_protect_cleanup
    l_safe_close (child_in);
    l_safe_close (child_out);
    if (! child_reaped)
      l_stop_child (child_pid);
    endif
  end_unwind_protect

  disp ("FEATOOL_BRIDGE_TRANSPORT:popen2=pass");
endfunction

function l_child ()
  disp ("READY 1");
  fflush (stdout);

  while (true)
    request = fgetl (stdin);
    if (! ischar (request))
      return;
    endif

    switch (request)
      case "REQ 1 alpha"
        disp ("RES 1 alpha");

      case "REQ 2 callback"
        disp ("CALL 7 ping");
        fflush (stdout);
        callback_reply = fgetl (stdin);
        if (! ischar (callback_reply) || ! strcmp (callback_reply, "CALLRES 7 pong"))
          disp ("ERR 2 callback-reply");
          fflush (stdout);
          return;
        endif
        disp ("RES 2 callback-ok");

      case "REQ 3 malformed"
        disp ("BROKEN 3");

      case "EXIT 0"
        _Exit (0);

      otherwise
        disp (["ERR unknown " request]);
    endswitch
    fflush (stdout);
  endwhile
endfunction

function l_send (fid, line)
  status = fputs (fid, [line "\n"]);
  if (status < 0 || fflush (fid) != 0)
    error ("cosmopolitan_bridge_transport:write", ...
           "could not write a transport frame");
  endif
endfunction

function line = l_read_line (fid, timeout_seconds)
  started = tic ();
  eagain = errno ("EAGAIN");
  while (toc (started) < timeout_seconds)
    line = fgetl (fid);
    if (ischar (line))
      return;
    endif
    if (feof (fid))
      error ("cosmopolitan_bridge_transport:eof", ...
             "transport child closed its output stream");
    endif
    if (errno () == eagain)
      fclear (fid);
      l_spin_wait (0.001);
      continue;
    endif
    error ("cosmopolitan_bridge_transport:read", ...
           "could not read a transport frame");
  endwhile
  error ("cosmopolitan_bridge_transport:timeout", ...
         "timed out waiting for a transport frame");
endfunction

function l_expect (actual, expected)
  if (! strcmp (actual, expected))
    error ("cosmopolitan_bridge_transport:protocol", ...
           "expected transport frame '%s', got '%s'", expected, actual);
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
    error ("cosmopolitan_bridge_transport:cleanup", ...
           "probe child could not be terminated and reaped");
  endif
endfunction
