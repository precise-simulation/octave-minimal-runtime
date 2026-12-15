function featool_pyruntime_real_tk_integration()
% FEATOOL_PYRUNTIME_REAL_TK_INTEGRATION Milestone 9 production-Tk gate.

l_require(exist('__featool_cosmopolitan_runtime__','builtin') == 5, ...
          'portable runtime discriminator is not a builtin');
l_require(strcmp(__featool_cosmopolitan_runtime__(),'featool-cosmopolitan-1'), ...
          'portable runtime discriminator has the wrong value');
l_require(pyengine('start',1,0,''), 'production Tk companion start failed');
owner = pyengine('owner');
l_require(isstruct(owner) && strcmp(owner.state,'READY') && ...
          strcmp(owner.transport,'companion') && owner.gui, ...
          'production Tk companion owner is not READY');
pid = owner.child_pid;

begin_state = pyengine('progress','begin', ...
    struct('value',0.1,'message','Milestone 9','title','Milestone 9 Tk','visible',false));
l_require(begin_state.active && ~begin_state.cancelled, 'real Tk progress begin failed');
cleanup_progress = onCleanup(@() l_end_progress()); %#ok<NASGU>
update_state = pyengine('progress','update',struct('value',0.6,'message','Working'));
l_require(update_state.active && ~update_state.cancelled, 'real Tk progress update failed');
poll_state = pyengine('progress','poll',struct());
l_require(poll_state.active && ~poll_state.cancelled, 'real Tk progress poll failed');
end_state = pyengine('progress','end',struct());
clear cleanup_progress
l_require(~end_state.active && ~end_state.cancelled, 'real Tk progress end failed');
l_require(pyengine('owner').child_pid == pid, 'progress lifecycle changed the companion child');

context = struct('callback',struct(),'caller',[],'ready',false,'pydlg',true);
setappdata(0,'pyruntime_context__',context);
cleanup_context = onCleanup(@() l_clear_context()); %#ok<NASGU>

kwargs = struct();
kwargs.data = {{'k','1'}};
kwargs.reserved = cell(1,0);
kwargs.visible = false;
action = struct();
action.row_index = 1;
action.type = 'uicontrol';
action.id = 'btn_expr_add_row';
action.ui_arg = [];
action.fcn_type = 'Callback';
action.fcn_oarg = cell(1,0);
actions(1) = action;
action.row_index = 2;
action.id = 'btn_expr_cancel';
actions(2) = action;
result = pyengine('call', {'uidlg_fes','DlgExpr',kwargs,true,false,actions});
l_require(isstruct(result) && result.consumed_rows == 2, ...
          'real Tk FES replay did not consume exactly two rows');
l_require(isfield(result,'result') && isstruct(result.result) && ...
          isfield(result.result,'callback') && strcmp(result.result.callback,'btn_expr_cancel'), ...
          'real Tk FES replay returned the wrong close callback');
context = getappdata(0,'pyruntime_context__');
l_require(isstruct(context) && isfield(context,'ready') && context.ready, ...
          'real Tk FEATool lifecycle callback did not acknowledge readiness');
l_require(pyengine('owner').child_pid == pid, 'real Tk FES replay changed the companion child');

fprintf('FEATOOL_PYRUNTIME_REAL_TK=pass pid=%d\n', pid);


%-------------------------------------------------------------------------%
function l_end_progress()

try, pyengine('progress','end',struct()); catch, end


%-------------------------------------------------------------------------%
function l_clear_context()

if(isappdata(0,'pyruntime_context__')), rmappdata(0,'pyruntime_context__'); end


%-------------------------------------------------------------------------%
function l_require(condition, message)

if(~condition), error('featool_ms9:real_tk', '%s', message), end
