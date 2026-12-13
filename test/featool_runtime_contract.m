function featool_runtime_contract(mode)
%FEATOOL_RUNTIME_CONTRACT Exercise Octave behaviors required by FEATool.
%
% This suite intentionally does not depend on FEATool source.  It provides a
% small behavioral contract for the stripped runtime and runner shims so that
% missing core functionality is detected before the full product integration
% qualification runs.
% Pass 'cosmopolitan-reduced' to omit the packaged-MEX case and to run without
% depending on Octave's installed script library.

  if nargin == 0
    mode = 'full';
  end
  reduced_cosmopolitan = strcmp(mode, 'cosmopolitan-reduced');

  if reduced_cosmopolitan
    tests = {
      @test_sparse_fem_stationary, ...
      @test_generalized_eigen, ...
      @test_backward_euler_transient, ...
      @test_sparse_newton, ...
      @test_model_persistence, ...
      @test_runner_primitives, ...
      @test_runner_cleanup_on_error, ...
      @test_external_process
    };
    names = {
      'sparse-fem-stationary', ...
      'generalized-eigen', ...
      'backward-euler-transient', ...
      'sparse-newton', ...
      'model-persistence', ...
      'runner-primitives', ...
      'runner-cleanup-on-error', ...
      'external-process'
    };
  else
    tests = {
      @test_sparse_fem_stationary, ...
      @test_generalized_eigen, ...
      @test_backward_euler_transient, ...
      @test_sparse_newton, ...
      @test_model_persistence, ...
      @test_runner_primitives, ...
      @test_runner_cleanup_on_error, ...
      @test_external_process
    };
    names = {
      'sparse-fem-stationary', ...
      'generalized-eigen', ...
      'backward-euler-transient', ...
      'sparse-newton', ...
      'model-persistence', ...
      'runner-primitives', ...
      'runner-cleanup-on-error', ...
      'external-process'
    };
  end

  for i = 1:numel(tests)
    try
      feval(tests{i});
    catch error_info
      fprintf(2, 'FEATOOL_CONTRACT:%s=fail\n', names{i});
      rethrow(error_info);
    end
    fprintf('FEATOOL_CONTRACT:%s=pass\n', names{i});
  end

  if ~reduced_cosmopolitan && strcmp(getenv('FEATOOL_EXPECT_PACKAGED_MEX'), '1')
    test_packaged_mex();
    fprintf('FEATOOL_CONTRACT:packaged-mex=pass\n');
  else
    fprintf('FEATOOL_CONTRACT:packaged-mex=skip\n');
  end

  fprintf('FEATOOL_RUNTIME_CONTRACT=pass\n');
end

function test_runner_cleanup_on_error()
  original_pwd = pwd();
  original_path = path();
  original_system_path = getenv('PATH');
  original_figure_visibility = get(0, 'defaultfigurevisible');
  env_name = 'FEATOOL_RUNTIME_CONTRACT_FAILURE_STATE';
  original_env = getenv(env_name);
  warning_id = 'Octave:shadowed-function';
  original_warning = warning('query', warning_id);
  work_dir = make_temp_dir();
  cleanup_dir = onCleanup(@() remove_temp_dir(work_dir));
  saw_expected_error = false;

  try
    mutate_runner_state_and_fail(work_dir, original_pwd, original_path, ...
      original_system_path, original_figure_visibility, env_name, ...
      original_env, warning_id, original_warning.state);
  catch error_info
    saw_expected_error = strcmp(error_info.identifier, ...
                                'featool:contract:intentionalFailure');
  end

  contract_assert(saw_expected_error);
  contract_assert(strcmp(pwd(), original_pwd));
  contract_assert(strcmp(path(), original_path));
  contract_assert(strcmp(getenv('PATH'), original_system_path));
  contract_assert(strcmp(get(0, 'defaultfigurevisible'), original_figure_visibility));
  contract_assert(strcmp(getenv(env_name), original_env));
  restored_warning = warning('query', warning_id);
  contract_assert(strcmp(restored_warning.state, original_warning.state));
  contract_assert(exist(contract_fullfile(work_dir, 'failure diary.log'), 'file') == 2);

  clear cleanup_dir;
end

function mutate_runner_state_and_fail(work_dir, original_pwd, original_path, ...
                                      original_system_path, ...
                                      original_figure_visibility, env_name, ...
                                      original_env, warning_id, warning_state)
  cleanup_state = onCleanup(@() restore_runner_state( ...
    original_pwd, original_path, original_system_path, ...
    original_figure_visibility, env_name, original_env, ...
    warning_id, warning_state));

  cd(work_dir);
  addpath(work_dir, '-begin');
  setenv(env_name, 'mutated-before-error');
  setenv('PATH', [work_dir, pathsep(), original_system_path]);
  if strcmp(original_figure_visibility, 'off')
    set(0, 'defaultfigurevisible', 'on');
  else
    set(0, 'defaultfigurevisible', 'off');
  end
  if strcmp(warning_state, 'off')
    warning('on', warning_id);
  else
    warning('off', warning_id);
  end
  diary(contract_fullfile(work_dir, 'failure diary.log'));
  fprintf('FEATOOL_FAILURE_DIARY_SENTINEL\n');
  error('featool:contract:intentionalFailure', ...
        'intentional runner cleanup contract failure');

  clear cleanup_state;
end

function test_packaged_mex()
  runtime_root = getenv('FEATOOL_OCTAVE_RUNTIME');
  contract_assert(~isempty(runtime_root));

  if contract_is_windows()
    qualification_dir = contract_fullfile(runtime_root, 'mingw64', 'share', ...
                                 'featool', 'qualification');
  else
    qualification_dir = contract_fullfile(runtime_root, 'share', 'featool', ...
                                 'qualification');
  end
  mex_file = contract_fullfile(qualification_dir, 'octave_runtime_mex_probe.mex');
  contract_assert(exist(mex_file, 'file') == 3 || exist(mex_file, 'file') == 2);

  original_path = path();
  cleanup_path = onCleanup(@() path(original_path));
  addpath(qualification_dir, '-begin');
  clear('octave_runtime_mex_probe');
  contract_assert(exist('octave_runtime_mex_probe', 'file') == 3);
  resolved_mex = which('octave_runtime_mex_probe');
  contract_assert(same_file_path(resolved_mex, mex_file));
  result = octave_runtime_mex_probe(41);
  contract_assert(result == 42);
  clear('octave_runtime_mex_probe');
  clear cleanup_path;
end

function same = same_file_path(left, right)
  left = strrep(left, '\', '/');
  right = strrep(right, '\', '/');
  if contract_is_windows()
    same = strcmpi(left, right);
  else
    same = strcmp(left, right);
  end
end

function test_generalized_eigen()
  [x, stiffness, mass] = assemble_line_problem(24);
  interior = 2:(numel(x) - 1);
  stiffness = stiffness(interior, interior);
  mass = mass(interior, interior);
  options = struct('tol', 1e-10, 'maxit', 500, 'disp', 0);

  [mode_shape, eigenvalue_matrix] = eigs(stiffness, mass, 1, 'sm', options);
  eigenvalue = eigenvalue_matrix(1, 1);
  residual = stiffness * mode_shape - eigenvalue .* (mass * mode_shape);

  contract_assert(eigenvalue > 9 && eigenvalue < 11);
  contract_assert(norm(residual, Inf) < 1e-8);
end

function test_sparse_fem_stationary()
  [x, stiffness, mass, load_vector] = assemble_line_problem(12);
  interior = 2:(numel(x) - 1);
  solution = zeros(size(x));
  solution(interior) = stiffness(interior, interior) \ load_vector(interior);
  expected = 0.5 .* x .* (1 - x);

  contract_assert(issparse(stiffness));
  contract_assert(issparse(mass));
  contract_assert(nnz(stiffness) > numel(x));
  contract_assert(norm(solution - expected, Inf) < 1e-12);
  contract_assert(norm(stiffness(interior, interior) * solution(interior) - ...
              load_vector(interior), Inf) < 1e-12);
end

function test_backward_euler_transient()
  [x, stiffness, mass] = assemble_line_problem(16);
  interior = 2:(numel(x) - 1);
  stiffness = stiffness(interior, interior);
  mass = mass(interior, interior);
  state = sin(pi .* x(interior));
  initial_norm = norm(state, 2);
  dt = 0.01;
  system_matrix = mass + dt .* stiffness;

  for step = 1:8
    rhs = mass * state;
    next_state = system_matrix \ rhs;
    contract_assert(norm(system_matrix * next_state - rhs, Inf) < 1e-11);
    contract_assert(all(isfinite(next_state)));
    state = next_state;
  end

  contract_assert(norm(state, 2) < initial_norm);
  contract_assert(norm(state, 2) > 0);
end

function test_sparse_newton()
  [x, stiffness, mass] = assemble_line_problem(14);
  interior = 2:(numel(x) - 1);
  stiffness = stiffness(interior, interior);
  mass = mass(interior, interior);
  target = 0.15 .* sin(pi .* x(interior));
  rhs = stiffness * target + mass * (target .^ 3);
  state = zeros(size(target));
  converged = false;

  for iteration = 1:12
    residual = stiffness * state + mass * (state .^ 3) - rhs;
    if norm(residual, Inf) < 1e-12
      converged = true;
      break;
    end

    diagonal = 3 .* state .^ 2;
    jacobian = stiffness + mass * sparse(1:numel(state), 1:numel(state), ...
                                         diagonal, numel(state), numel(state));
    increment = -(jacobian \ residual);
    state = state + increment;
  end

  contract_assert(converged || norm(stiffness * state + mass * (state .^ 3) - rhs, Inf) < 1e-12);
  contract_assert(norm(state - target, Inf) < 1e-10);
end

function test_model_persistence()
  work_dir = make_temp_dir();
  cleanup_dir = onCleanup(@() remove_temp_dir(work_dir));
  [x, stiffness, mass, load_vector] = assemble_line_problem(8);

  model = struct();
  model.grid = struct('points', x, 'cells', [(1:8)', (2:9)']);
  model.stiffness = stiffness;
  model.mass = mass;
  model.load = load_vector;
  model.fields = {'u', 'v'};
  model.metadata = struct('solver', 'stationary', 'order', 1, ...
                          'flags', logical([1, 0, 1]));

  model_file = contract_fullfile(work_dir, 'model roundtrip.mat');
  save('-v7', model_file, 'model');
  loaded = load(model_file, 'model');

  contract_assert(isfield(loaded, 'model'));
  contract_assert(issparse(loaded.model.stiffness));
  contract_assert(issparse(loaded.model.mass));
  contract_assert(all(size(loaded.model.grid.cells) == size(model.grid.cells)) ...
                  && all(loaded.model.grid.cells(:) == model.grid.cells(:)));
  contract_assert(norm(loaded.model.stiffness - model.stiffness, 1) == 0);
  contract_assert(norm(loaded.model.mass - model.mass, 1) == 0);
  contract_assert(all(strcmp(loaded.model.fields, model.fields)));
  contract_assert(strcmp(loaded.model.metadata.solver, 'stationary'));

  clear cleanup_dir;
end

function test_runner_primitives()
  original_pwd = pwd();
  original_path = path();
  original_system_path = getenv('PATH');
  original_figure_visibility = get(0, 'defaultfigurevisible');
  env_name = 'FEATOOL_RUNTIME_CONTRACT_STATE';
  original_env = getenv(env_name);
  warning_id = 'Octave:shadowed-function';
  original_warning = warning('query', warning_id);
  work_dir = make_temp_dir();
  cleanup_dir = onCleanup(@() remove_temp_dir(work_dir));
  cleanup_state = onCleanup(@() restore_runner_state( ...
    original_pwd, original_path, original_system_path, ...
    original_figure_visibility, env_name, original_env, ...
    warning_id, original_warning.state));

  cd(work_dir);
  setenv(env_name, 'mutated');
  setenv('PATH', [work_dir, pathsep(), original_system_path]);
  if strcmp(original_figure_visibility, 'off')
    set(0, 'defaultfigurevisible', 'on');
  else
    set(0, 'defaultfigurevisible', 'off');
  end
  if strcmp(original_warning.state, 'off')
    warning('on', warning_id);
  else
    warning('off', warning_id);
  end

  probe_file = contract_fullfile(work_dir, 'featool_contract_path_probe.m');
  fid = fopen(probe_file, 'w');
  contract_assert(fid >= 0);
  fprintf(fid, 'function value = featool_contract_path_probe()\n');
  fprintf(fid, '  value = ''path-ok'';\n');
  fprintf(fid, 'end\n');
  fclose(fid);
  addpath(work_dir, '-begin');
  contract_assert(strcmp(featool_contract_path_probe(), 'path-ok'));

  diary_file = contract_fullfile(work_dir, 'runner diary.log');
  diary(diary_file);
  fprintf('FEATOOL_DIARY_SENTINEL\n');
  diary('off');
  diary_text = contract_fileread(diary_file);
  contract_assert(~isempty(strfind(diary_text, 'FEATOOL_DIARY_SENTINEL')));

  report = struct();
  report.run_id = 'runner-contract';
  report.counts = struct('passed', 2, 'failed', 0, 'skipped', 1);
  report.tests = {'stationary', 'transient', 'skip'};
  encoded = jsonencode(report);
  report_file = contract_fullfile(work_dir, 'runner report.json');
  fid = fopen(report_file, 'w');
  contract_assert(fid >= 0);
  written = fwrite(fid, encoded, 'char');
  fclose(fid);
  contract_assert(written == numel(encoded));
  decoded = jsondecode(contract_fileread(report_file));
  contract_assert(strcmp(decoded.run_id, report.run_id));
  contract_assert(decoded.counts.passed == 2);
  contract_assert(decoded.counts.failed == 0);

  clear('featool_contract_path_probe');
  clear cleanup_state;

  contract_assert(strcmp(pwd(), original_pwd));
  contract_assert(strcmp(path(), original_path));
  contract_assert(strcmp(getenv('PATH'), original_system_path));
  contract_assert(strcmp(get(0, 'defaultfigurevisible'), original_figure_visibility));
  contract_assert(strcmp(getenv(env_name), original_env));
  restored_warning = warning('query', warning_id);
  contract_assert(strcmp(restored_warning.state, original_warning.state));

  if strcmp(getenv('FEATOOL_EXPECT_LD_LIBRARY_PATH_ISOLATION'), '1')
    contract_assert(~contract_is_windows() && ~contract_is_macos());
    contract_assert(isempty(getenv('LD_LIBRARY_PATH')));
  end

  clear cleanup_dir;
end

function test_external_process()
  work_dir = make_temp_dir();
  cleanup_dir = onCleanup(@() remove_temp_dir(work_dir));
  argument = 'argument with spaces';

  if contract_is_windows()
    helper = contract_fullfile(work_dir, 'helper with spaces.cmd');
    fid = fopen(helper, 'w');
    contract_assert(fid >= 0);
    fprintf(fid, '@echo off\r\n');
    fprintf(fid, 'if "%%~1"=="fail" exit /b 7\r\n');
    fprintf(fid, 'echo FEATOOL_HELPER_OK:%%~1\r\n');
    fprintf(fid, 'exit /b 0\r\n');
    fclose(fid);
    success_command = sprintf('cmd /d /s /c ""%s" "%s""', helper, argument);
    failure_command = sprintf('cmd /d /s /c ""%s" "fail""', helper);
  else
    helper = contract_fullfile(work_dir, 'helper with spaces.sh');
    fid = fopen(helper, 'w');
    contract_assert(fid >= 0);
    fprintf(fid, '#!/bin/sh\n');
    fprintf(fid, 'if [ "$1" = "fail" ]; then exit 7; fi\n');
    fprintf(fid, 'printf "FEATOOL_HELPER_OK:%%s\\n" "$1"\n');
    fclose(fid);
    success_command = sprintf('/bin/sh "%s" "%s"', helper, argument);
    failure_command = sprintf('/bin/sh "%s" "fail"', helper);
  end

  [status, output] = system(success_command);
  contract_assert(status == 0);
  contract_assert(~isempty(strfind(output, ['FEATOOL_HELPER_OK:', argument])));

  [status, ~] = system(failure_command);
  contract_assert(status == 7);

  status = system(success_command);
  contract_assert(status == 0);
  status = system(failure_command);
  contract_assert(status == 7);

  clear cleanup_dir;
end

function [x, stiffness, mass, load_vector] = assemble_line_problem(element_count)
  node_count = element_count + 1;
  x = linspace(0, 1, node_count)';
  stiffness_i = zeros(4 * element_count, 1);
  stiffness_j = zeros(4 * element_count, 1);
  stiffness_v = zeros(4 * element_count, 1);
  mass_v = zeros(4 * element_count, 1);
  load_vector = zeros(node_count, 1);

  for element = 1:element_count
    nodes = [element, element + 1];
    h = x(nodes(2)) - x(nodes(1));
    local_stiffness = (1 / h) .* [1, -1; -1, 1];
    local_mass = (h / 6) .* [2, 1; 1, 2];
    local_load = (h / 2) .* [1; 1];
    entries = (4 * (element - 1) + 1):(4 * element);

    stiffness_i(entries) = [nodes(1); nodes(1); nodes(2); nodes(2)];
    stiffness_j(entries) = [nodes(1); nodes(2); nodes(1); nodes(2)];
    stiffness_v(entries) = local_stiffness(:);
    mass_v(entries) = local_mass(:);
    load_vector(nodes) = load_vector(nodes) + local_load;
  end

  stiffness = sparse(stiffness_i, stiffness_j, stiffness_v, ...
                     node_count, node_count);
  mass = sparse(stiffness_i, stiffness_j, mass_v, node_count, node_count);
end

function work_dir = make_temp_dir()
  work_dir = [tempname(), ' featool contract'];
  separators = find(work_dir == '/' | work_dir == char(92));
  contract_assert(~isempty(separators));
  split_at = separators(end);
  parent = work_dir(1:(split_at - 1));
  dirname = work_dir((split_at + 1):end);
  [created, message] = __mkdir__(parent, dirname);
  contract_assert(created, message);
end

function contract_assert(condition, message)
  if nargin < 2
    message = 'runtime contract assertion failed';
  end
  if isempty(condition) || ~all(condition(:))
    error('featool:contract:assertionFailed', '%s', message);
  end
end

function result = contract_fullfile(varargin)
  separator = filesep();
  result = varargin{1};
  for i = 2:nargin
    component = varargin{i};
    while numel(result) > 1 && (result(end) == '/' || result(end) == char(92))
      result(end) = [];
    end
    while ~isempty(component) && (component(1) == '/' || component(1) == char(92))
      component(1) = [];
    end
    if isempty(result)
      result = component;
    elseif ~isempty(component)
      result = [result, separator, component];
    end
  end
end

function contents = contract_fileread(filename)
  fid = fopen(filename, 'rb');
  contract_assert(fid >= 0, ['could not open ', filename]);
  contents = fread(fid, Inf, '*char')';
  fclose(fid);
end

function result = contract_is_windows()
  result = strcmp(getenv('OS'), 'Windows_NT');
  if ~result
    info = uname();
    result = ~isempty(strfind(info.sysname, 'Windows')) ...
             || ~isempty(strfind(info.sysname, 'MINGW')) ...
             || ~isempty(strfind(info.sysname, 'MSYS')) ...
             || ~isempty(strfind(info.sysname, 'CYGWIN'));
  end
end

function result = contract_is_macos()
  info = uname();
  result = strcmp(info.sysname, 'Darwin');
end

function restore_runner_state(original_pwd, original_path, original_system_path, ...
                              original_figure_visibility, env_name, original_env, ...
                              warning_id, warning_state)
  diary('off');
  cd(original_pwd);
  path(original_path);
  setenv('PATH', original_system_path);
  set(0, 'defaultfigurevisible', original_figure_visibility);
  setenv(env_name, original_env);
  warning(warning_state, warning_id);
end

function remove_temp_dir(work_dir)
  if exist(work_dir, 'dir')
    rmdir(work_dir, 's');
  end
end
