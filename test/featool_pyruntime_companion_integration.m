function featool_pyruntime_companion_integration(mode)
% FEATOOL_PYRUNTIME_COMPANION_INTEGRATION Milestone 9 exact-APE host gates.

if(nargin ~= 1 || ~ischar(mode))
  error('featool_ms9:usage', 'One character-row qualification mode is required.')
end

l_require(exist('__featool_cosmopolitan_runtime__','builtin') == 5, ...
          'portable runtime discriminator is not a builtin');
l_require(strcmp(__featool_cosmopolitan_runtime__(),'featool-cosmopolitan-1'), ...
          'portable runtime discriminator has the wrong value');
info = pyengine('runtime');
l_require(isstruct(info) && isfield(info,'available') && info.available, ...
          'portable companion runtime is unavailable');
l_require(strcmp(info.implementation,'CPython') && strcmp(info.version,'3.14.10'), ...
          'portable companion Python identity is wrong');

switch(mode)
  case 'production'
    l_production_gate();
  case 'backend'
    l_backend_gate();
  case 'codec'
    l_codec_gate();
  case 'terminal'
    l_terminal_gate();
  case 'write_failure'
    l_write_failure_gate();
  case 'delay'
    l_delay_gate();
  case 'init_fail'
    l_init_fail_gate();
  case 'idle_death'
    l_idle_death_gate();
  otherwise
    error('featool_ms9:usage', 'Unknown qualification mode: %s', mode)
end


%-------------------------------------------------------------------------%
function l_production_gate()

l_require(pyengine('start',0,0,''), 'first production companion start failed');
owner1 = pyengine('owner');
l_ready_owner(owner1);
pid = owner1.child_pid;
l_require(pyengine('check'), 'production companion CHECK failed after start');

pyengine('stop');
l_require(~pyengine('check'), 'STOP did not disable FEATool Python use');
stopped = pyengine('owner');
l_ready_owner(stopped);
l_require(stopped.child_pid == pid, 'STOP changed the companion child');

l_require(pyengine('start',0,0,''), 'equivalent re-enable failed');
owner2 = pyengine('owner');
l_ready_owner(owner2);
l_require(owner2.child_pid == pid, 'equivalent re-enable spawned a second child');

pyengine('clear');
l_require(~pyengine('check'), 'CLEAR did not disable FEATool Python use');
cleared = pyengine('owner');
l_ready_owner(cleared);
l_require(cleared.child_pid == pid, 'CLEAR changed the companion child');
l_require(pyengine('start',0,0,''), 'equivalent re-enable after CLEAR failed');
after_clear = pyengine('owner');
l_ready_owner(after_clear);
l_require(after_clear.child_pid == pid, 'CLEAR re-enable spawned a second child');

pyengine('stop');
me = l_expect_error(@() pyengine('start',0,1,''), 'pyengine:restart_required');
l_require(~isempty(strfind(me.message,'require restart')), ...
          'changed-options re-enable did not report restart requirement');
changed = pyengine('state');
l_require(~changed.enabled, 'changed-options failure unexpectedly re-enabled FEATool');
l_ready_owner(changed.owner);
l_require(changed.owner.child_pid == pid, 'changed-options failure destroyed the healthy child');

l_require(pyengine('start',0,0,''), 'equivalent re-enable after changed options failed');
owner3 = pyengine('owner');
l_ready_owner(owner3);
l_require(owner3.child_pid == pid, 'post-failure equivalent re-enable spawned a second child');
fprintf('FEATOOL_PYRUNTIME_R2=pass pid=%d\n', pid);

me = l_expect_error(@() pyengine('call', {'progress','show',struct()}), 'pyengine:backend');
l_require(~isempty(strfind(me.message,'gui=false')), ...
          'ordinary backend failure was not attributable to GUI-disabled progress');
after_failure = pyengine('owner');
l_ready_owner(after_failure);
l_require(after_failure.child_pid == pid, 'ordinary backend failure changed the child');
l_require(pyengine('start',0,0,''), 'READY backend was not reusable after res ok=false');
l_require(pyengine('owner').child_pid == pid, 'backend reuse spawned a replacement child');
fprintf('FEATOOL_PYRUNTIME_F1=pass pid=%d\n', pid);


%-------------------------------------------------------------------------%
function l_backend_gate()

l_require(pyengine('start',1,0,''), 'fixture backend start failed');
owner = pyengine('owner');
l_ready_owner(owner);
pid = owner.child_pid;

if(isappdata(0,'ms9_notify_seen')), rmappdata(0,'ms9_notify_seen'); end
callbacks = struct('ms9_notify',@l_notify_callback, ...
                   'ms9_request',@l_request_callback);
l_install_callback_context(callbacks);
try
  result = pyengine('call', {'uidlg','ms9_callback',struct(),true,true});
catch me
  l_clear_callback_context();
  rethrow(me)
end
l_clear_callback_context();
l_require(isappdata(0,'ms9_notify_seen') && getappdata(0,'ms9_notify_seen'), ...
          'zero-output callback did not run synchronously');
rmappdata(0,'ms9_notify_seen');
l_require(isstruct(result) && isfield(result,'callback') && strcmp(result.callback,'done'), ...
          'callback request did not produce the final backend result');
l_require(isfield(result,'request_value') && result.request_value == 73, ...
          'two-output callback reply was not returned to Python');
l_require(pyengine('owner').child_pid == pid, 'callback request changed the child');

modal_started = tic();
modal_result = pyengine('call', {'uidlg','ms9_modal_wait',struct(),true,true});
modal_elapsed = toc(modal_started);
l_require(isstruct(modal_result) && isfield(modal_result,'modal') && ...
          strcmp(modal_result.modal,'done'), 'modal idle-wait operation returned the wrong value');
l_require(modal_elapsed >= 30, 'modal idle-wait fixture did not exceed the partial-frame deadline');
fprintf('FEATOOL_PYRUNTIME_R3=pass pid=%d\n', pid);

progress_begin = pyengine('call', ...
    {'progress','begin',struct('value',0.1,'message','starting')});
l_require(isstruct(progress_begin) && progress_begin.active && ~progress_begin.cancelled, ...
          'progress begin did not activate the backend service');
progress_update = pyengine('call', ...
    {'progress','update',struct('value',0.5,'message','working')});
l_require(isstruct(progress_update) && progress_update.active && ~progress_update.cancelled, ...
          'progress update did not preserve the active backend service');
progress_poll = pyengine('call', {'progress','poll',struct()});
l_require(isstruct(progress_poll) && progress_poll.active && ~progress_poll.cancelled, ...
          'progress poll did not preserve the active backend service');
progress_end = pyengine('call', {'progress','end',struct()});
l_require(isstruct(progress_end) && ~progress_end.active && ~progress_end.cancelled, ...
          'progress end did not close the backend service');

actions = {struct('type','set','id','a'), struct('type','close','id','b')};
if(isappdata(0,'ms9_fes_notify_seen')), rmappdata(0,'ms9_fes_notify_seen'); end
l_install_callback_context(struct('ms9_fes_notify',@l_fes_notify_callback));
setappdata(0,'fes_playback_context__',struct('active',true));
try
  fes_result = pyengine('call', ...
      {'uidlg_fes','ms9_fes',struct('value',1),true,true,actions});
catch me
  l_clear_fes_context();
  l_clear_callback_context();
  rethrow(me)
end
l_clear_fes_context();
l_clear_callback_context();
l_require(isappdata(0,'ms9_fes_notify_seen') && getappdata(0,'ms9_fes_notify_seen'), ...
          'uidlg_fes did not execute its synchronous host callback');
rmappdata(0,'ms9_fes_notify_seen');
l_require(isstruct(fes_result) && fes_result.consumed_rows == 2, ...
          'uidlg_fes did not consume the expected action rows');
l_require(iscell(fes_result.result) && numel(fes_result.result) == 2, ...
          'uidlg_fes action-cell result was not preserved');
l_require(strcmp(fes_result.fes_eval_error,'Invalid FES replay host-evaluation request.'), ...
          'uidlg_fes did not execute the two-output FES evaluation dispatcher');
l_require(strcmp(fes_result.fes_action_error,'Invalid FES replay host-action request.'), ...
          'uidlg_fes did not execute the two-output FES action dispatcher');
fprintf('FEATOOL_PYRUNTIME_R4=pass pid=%d\n', pid);

me = l_expect_error(@() pyengine('call', ...
    {'uidlg','ms9_backend_fail',struct(),true,true}), 'pyengine:backend');
l_require(~isempty(strfind(me.message,'intentional reusable backend failure')), ...
          'fixture backend failure was not attributable');
l_ready_owner(pyengine('owner'));
l_require(pyengine('owner').child_pid == pid, 'fixture backend failure changed the child');
followup = pyengine('call', {'uidlg','ms9_reuse',struct(),true,true});
l_require(isstruct(followup) && isfield(followup,'reuse') && followup.reuse, ...
          'follow-up after reusable backend failure failed');

l_install_callback_context(struct());
try
  me = l_expect_error(@() pyengine('call', ...
      {'uidlg','ms9_callback_fail',struct(),true,true}), 'pyengine:backend');
catch caught
  l_clear_callback_context();
  rethrow(caught)
end
l_clear_callback_context();
l_require(~isempty(strfind(me.message,'pyruntime_host_callback:event')), ...
          'callback failure was not attributable to the synchronous dispatcher');
l_ready_owner(pyengine('owner'));
l_require(pyengine('owner').child_pid == pid, 'callback failure changed the child');
followup = pyengine('call', {'uidlg','ms9_reuse',struct(),true,true});
l_require(isstruct(followup) && isfield(followup,'reuse') && followup.reuse, ...
          'outer framing was not reusable after cbres ok=false');
fprintf('FEATOOL_PYRUNTIME_F4=pass pid=%d\n', pid);


%-------------------------------------------------------------------------%
function l_codec_gate()

l_require(pyengine('start',0,0,''), 'codec fixture start failed');
pid = pyengine('owner').child_pid;

payload = struct();
payload.numeric_empty = [];
payload.cell_empty = cell(1,0);
payload.row = [1,2,3];
payload.column = [1;2;3];
payload.matrix = [1,2;3,4];
payload.logical_matrix = logical([1,0;1,0]);
payload.struct_array = struct('a',{1,2},'b',{'x','y'});
zero_field = struct();
zero_field(1,2) = struct();
payload.zero_field_struct_array = zero_field;
payload.text = 'café λ';
payload.nan_value = NaN;
payload.inf_value = Inf;
payload.none_sentinel = struct('featool_pydlg_none',true);

result = pyengine('call', {'progress','codec',payload});
l_require(isnumeric(result.numeric_empty) && isempty(result.numeric_empty) && ...
          size(result.numeric_empty,1) == 0 && size(result.numeric_empty,2) == 0, ...
          'numeric empty did not preserve its 0x0 shape');
l_require(iscell(result.cell_empty) && size(result.cell_empty,1) == 1 && ...
          size(result.cell_empty,2) == 0, 'cell(1,0) was not distinct from numeric empty');
l_require(isequal(result.row,[1,2,3]), 'row-vector orientation was not preserved');
l_require(isequal(result.column,[1;2;3]), 'column-vector orientation was not preserved');
l_require(isequal(result.matrix,[1,2;3,4]), 'matrix column-major data was not preserved');
l_require(islogical(result.logical_matrix) && ...
          isequal(result.logical_matrix,logical([1,0;1,0])), ...
          'logical array shape/data was not preserved');
l_require(isstruct(result.struct_array) && size(result.struct_array,2) == 2 && ...
          result.struct_array(2).a == 2 && strcmp(result.struct_array(2).b,'y'), ...
          'struct array was not preserved');
l_require(isstruct(result.zero_field_struct_array) && ...
          size(result.zero_field_struct_array,1) == 1 && ...
          size(result.zero_field_struct_array,2) == 2 && ...
          isempty(fieldnames(result.zero_field_struct_array)), ...
          'zero-field struct array was not preserved');
l_require(strcmp(result.text,'café λ'), 'UTF-8 text was not preserved');
l_require(isnan(result.nan_value) && isinf(result.inf_value) && result.inf_value > 0, ...
          'NaN/Inf values were not preserved');
l_require(isstruct(result.none_value) && ...
          isfield(result.none_value,'featool_pydlg_none') && ...
          isequal(result.none_value.featool_pydlg_none,true), ...
          'tagged Python None did not decode to the exact FEATool sentinel');

l_expect_error(@() pyengine('call', ...
    {'progress','reject',struct('featool_bridge_type__','ordinary')}), 'pyengine:value');
l_expect_error(@() pyengine('call', ...
    {'progress','reject',struct('value',1+2i)}), 'pyengine:value');
l_expect_error(@() pyengine('call', ...
    {'progress','reject',struct('value',sparse(1,1,1,1,1))}), 'pyengine:value');
l_expect_error(@() pyengine('call', ...
    {'progress','reject',struct('value',@sin)}), 'pyengine:value');
object_value = onCleanup(@() l_noop());
l_expect_error(@() pyengine('call', ...
    {'progress','reject',struct('value',object_value)}), 'pyengine:value');
clear object_value

l_ready_owner(pyengine('owner'));
l_require(pyengine('owner').child_pid == pid, 'local codec rejection changed the child');
l_require(pyengine('call', {'progress','ping',struct()}), ...
          'codec channel was not reusable after local rejections');
fprintf('FEATOOL_PYRUNTIME_R5=pass pid=%d\n', pid);


%-------------------------------------------------------------------------%
function l_terminal_gate()

fixture = getenv('FEATOOL_MS9_FIXTURE_MODE');
l_require(~isempty(fixture), 'terminal fixture mode is missing');
l_require(pyengine('start',0,0,''), 'terminal fixture did not reach READY');
owner = pyengine('owner');
l_ready_owner(owner);
pid = owner.child_pid;

l_expect_error(@() pyengine('call', {'progress','trigger',struct()}), ...
               'pyengine:restart_required');
failed = pyengine('owner');
l_require(strcmp(failed.state,'FAILED'), 'protocol/transport corruption did not become terminal');
l_require(failed.child_pid == pid, 'terminal owner identity changed');
l_require(failed.child_in < 0 && failed.child_out < 0, ...
          'terminal owner retained live stream handles');
l_expect_error(@() pyengine('start',0,0,''), 'pyengine:restart_required');
l_require(pyengine('owner').child_pid == pid, 'terminal restart spawned a replacement child');
fprintf('FEATOOL_PYRUNTIME_F2=pass mode=%s pid=%d\n', fixture, pid);


%-------------------------------------------------------------------------%
function l_write_failure_gate()

l_require(pyengine('start',0,0,''), 'write-failure fixture did not reach READY');
owner = pyengine('owner');
pid = owner.child_pid;
l_spin(0.35);
l_expect_error(@() pyengine('call', {'progress','trigger',struct()}), ...
               'pyengine:restart_required');
failed = pyengine('owner');
l_require(strcmp(failed.state,'FAILED') && failed.child_pid == pid, ...
          'write failure did not become terminal on the same owner');
l_expect_error(@() pyengine('start',0,0,''), 'pyengine:restart_required');
l_require(pyengine('owner').child_pid == pid, 'write failure spawned a replacement child');
fprintf('FEATOOL_PYRUNTIME_F2=pass mode=write-failure pid=%d\n', pid);


%-------------------------------------------------------------------------%
function l_delay_gate()

l_require(pyengine('start',0,0,''), 'delayed live-child response was treated as EOF');
owner = pyengine('owner');
l_ready_owner(owner);
l_require(pyengine('call', {'progress','after_delay',struct()}), ...
          'delayed fixture channel was not reusable');
fprintf('FEATOOL_PYRUNTIME_F3=pass pid=%d\n', owner.child_pid);


%-------------------------------------------------------------------------%
function l_init_fail_gate()

l_expect_error(@() pyengine('start',0,0,''), 'pyengine:restart_required');
failed = pyengine('owner');
l_require(~isempty(failed) && strcmp(failed.state,'FAILED'), ...
          'first init failure did not leave a terminal owner');
pid = failed.child_pid;
l_require(pid > 0, 'first init failure did not record the child identity');
l_require(l_reaped(pid), 'first init failure did not reap the child');
l_expect_error(@() pyengine('start',0,0,''), 'pyengine:restart_required');
l_require(pyengine('owner').child_pid == pid, 'failed first init spawned a replacement child');
fprintf('FEATOOL_PYRUNTIME_F5=pass case=init-failure pid=%d\n', pid);


%-------------------------------------------------------------------------%
function l_idle_death_gate()

l_require(pyengine('start',0,0,''), 'idle-death production start failed');
owner = pyengine('owner');
l_ready_owner(owner);
pid = owner.child_pid;
signals = SIG();
l_require(isfield(signals,'KILL'), 'SIGKILL is unavailable');
kill(pid,signals.KILL);

started = tic();
alive = true;
while(toc(started) < 5)
  alive = pyengine('check');
  if(~alive), break, end
  l_spin(0.01);
end
l_require(~alive, 'CHECK did not observe idle child death');
failed = pyengine('owner');
l_require(strcmp(failed.state,'FAILED'), 'idle child death did not become terminal');
l_require(failed.child_pid == pid && failed.child_in < 0 && failed.child_out < 0, ...
          'idle child death did not close the original owner streams');
l_expect_error(@() pyengine('start',0,0,''), 'pyengine:restart_required');
l_require(pyengine('owner').child_pid == pid, 'idle child death spawned a replacement child');
fprintf('FEATOOL_PYRUNTIME_F5=pass case=idle-death pid=%d\n', pid);


%-------------------------------------------------------------------------%
function l_install_callback_context(callbacks)

key = 'pyruntime_context__';
if(isappdata(0,key)), rmappdata(0,key); end
context = struct('callback',callbacks, 'caller','ms9_exact_ape', ...
                 'pydlg',false, 'ready',false);
setappdata(0,key,context);


%-------------------------------------------------------------------------%
function l_clear_callback_context()

key = 'pyruntime_context__';
if(isappdata(0,key)), rmappdata(0,key); end


%-------------------------------------------------------------------------%
function l_clear_fes_context()

key = 'fes_playback_context__';
if(isappdata(0,key)), rmappdata(0,key); end


%-------------------------------------------------------------------------%
function l_notify_callback(payload)

l_require(isstruct(payload) && isfield(payload,'value') && payload.value == 41, ...
          'zero-output callback payload is wrong');
setappdata(0,'ms9_notify_seen',true);


%-------------------------------------------------------------------------%
function [result, reply_error] = l_request_callback(payload)

l_require(isstruct(payload) && isfield(payload,'value') && payload.value == 42, ...
          'two-output callback payload is wrong');
result = 73;
reply_error = '';


%-------------------------------------------------------------------------%
function l_fes_notify_callback(payload)

l_require(isstruct(payload) && isfield(payload,'value') && payload.value == 84, ...
          'FES callback payload is wrong');
setappdata(0,'ms9_fes_notify_seen',true);


%-------------------------------------------------------------------------%
function l_ready_owner(owner)

l_require(isstruct(owner) && isfield(owner,'state') && strcmp(owner.state,'READY'), ...
          'owner is not READY');
l_require(isfield(owner,'transport') && strcmp(owner.transport,'companion'), ...
          'owner is not the companion transport');
l_require(isfield(owner,'child_pid') && owner.child_pid > 0, ...
          'owner child pid is invalid');


%-------------------------------------------------------------------------%
function me = l_expect_error(fcn, identifier)

try
  fcn();
catch me
  l_require(strcmp(me.identifier,identifier), ...
            ['unexpected error identifier: ',me.identifier,' expected ',identifier]);
  return
end
error('featool_ms9:expected_error', 'Expected error %s was not raised.', identifier)


%-------------------------------------------------------------------------%
function tf = l_reaped(pid)

tf = false;
started = tic();
while(toc(started) < 3)
  [waited_pid,~,wait_message] = waitpid(pid,WNOHANG());
  if(waited_pid == pid)
    tf = true;
    return
  end
  if(waited_pid < 0)
    if(~isempty(strfind(lower(char(wait_message)),'no child')))
      tf = true;
      return
    end
    error('featool_ms9:waitpid', ...
          'waitpid failed while checking child %d: %s', pid, char(wait_message))
  end
  l_spin(0.01);
end


%-------------------------------------------------------------------------%
function l_spin(seconds)

started = tic();
while(toc(started) < seconds)
end


%-------------------------------------------------------------------------%
function l_noop()


%-------------------------------------------------------------------------%
function l_require(condition, message)

if(~condition)
  error('featool_ms9:assert', '%s', message)
end
