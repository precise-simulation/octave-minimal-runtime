function octave_runtime_contract()
%OCTAVE_RUNTIME_CONTRACT Exercise required standalone Octave runtime behaviors.
%
% This suite intentionally does not depend on application source.  It provides a
% small behavioral contract for the stripped runtime and runner shims so that
% missing core functionality is detected before the full product integration
% qualification runs.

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

  for i = 1:numel(tests)
    try
      feval(tests{i});
    catch error_info
      fprintf(2, 'OCTAVE_RUNTIME_CONTRACT:%s=fail\n', names{i});
      rethrow(error_info);
    end
    fprintf('OCTAVE_RUNTIME_CONTRACT:%s=pass\n', names{i});
  end

  if strcmp(getenv('OCTAVE_RUNTIME_EXPECT_PACKAGED_MEX'), '1')
    test_packaged_mex();
    fprintf('OCTAVE_RUNTIME_CONTRACT:packaged-mex=pass\n');
  else
    fprintf('OCTAVE_RUNTIME_CONTRACT:packaged-mex=skip\n');
  end

  fprintf('OCTAVE_RUNTIME_CONTRACT=pass\n');
end

function test_runner_cleanup_on_error()
  original_pwd = pwd();
  original_path = path();
  original_system_path = getenv('PATH');
  original_figure_visibility = get(0, 'defaultfigurevisible');
  env_name = 'OCTAVE_RUNTIME_CONTRACT_FAILURE_STATE';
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
                                'octave-runtime:contract:intentionalFailure');
  end

  assert(saw_expected_error);
  assert(strcmp(pwd(), original_pwd));
  assert(strcmp(path(), original_path));
  assert(strcmp(getenv('PATH'), original_system_path));
  assert(strcmp(get(0, 'defaultfigurevisible'), original_figure_visibility));
  assert(strcmp(getenv(env_name), original_env));
  restored_warning = warning('query', warning_id);
  assert(strcmp(restored_warning.state, original_warning.state));
  assert(exist(fullfile(work_dir, 'failure diary.log'), 'file') == 2);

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
  diary(fullfile(work_dir, 'failure diary.log'));
  fprintf('OCTAVE_RUNTIME_FAILURE_DIARY_SENTINEL\n');
  error('octave-runtime:contract:intentionalFailure', ...
        'intentional runner cleanup contract failure');

  clear cleanup_state;
end

function test_packaged_mex()
  runtime_root = getenv('OCTAVE_MINIMAL_RUNTIME');
  assert(~isempty(runtime_root));

  if ispc()
    qualification_dir = fullfile(runtime_root, 'mingw64', 'share', ...
                                 'octave-minimal-runtime', 'qualification');
  else
    qualification_dir = fullfile(runtime_root, 'share', 'octave-minimal-runtime', ...
                                 'qualification');
  end
  mex_file = fullfile(qualification_dir, 'octave_runtime_mex_probe.mex');
  assert(exist(mex_file, 'file') == 3 || exist(mex_file, 'file') == 2);

  original_path = path();
  cleanup_path = onCleanup(@() path(original_path));
  addpath(qualification_dir, '-begin');
  clear('octave_runtime_mex_probe');
  assert(exist('octave_runtime_mex_probe', 'file') == 3);
  resolved_mex = which('octave_runtime_mex_probe');
  assert(same_file_path(resolved_mex, mex_file));
  result = octave_runtime_mex_probe(41);
  assert(result == 42);
  clear('octave_runtime_mex_probe');
  clear cleanup_path;
end

function same = same_file_path(left, right)
  left = strrep(left, '\', '/');
  right = strrep(right, '\', '/');
  if ispc()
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

  assert(eigenvalue > 9 && eigenvalue < 11);
  assert(norm(residual, Inf) < 1e-8);
end

function test_sparse_fem_stationary()
  [x, stiffness, mass, load_vector] = assemble_line_problem(12);
  interior = 2:(numel(x) - 1);
  solution = zeros(size(x));
  solution(interior) = stiffness(interior, interior) \ load_vector(interior);
  expected = 0.5 .* x .* (1 - x);

  assert(issparse(stiffness));
  assert(issparse(mass));
  assert(nnz(stiffness) > numel(x));
  assert(norm(solution - expected, Inf) < 1e-12);
  assert(norm(stiffness(interior, interior) * solution(interior) - ...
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
    assert(norm(system_matrix * next_state - rhs, Inf) < 1e-11);
    assert(all(isfinite(next_state)));
    state = next_state;
  end

  assert(norm(state, 2) < initial_norm);
  assert(norm(state, 2) > 0);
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

    jacobian = stiffness + mass * spdiags(3 .* state .^ 2, 0, ...
                                          numel(state), numel(state));
    increment = -(jacobian \ residual);
    state = state + increment;
  end

  assert(converged || norm(stiffness * state + mass * (state .^ 3) - rhs, Inf) < 1e-12);
  assert(norm(state - target, Inf) < 1e-10);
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

  model_file = fullfile(work_dir, 'model roundtrip.mat');
  save('-v7', model_file, 'model');
  loaded = load(model_file, 'model');

  assert(isfield(loaded, 'model'));
  assert(issparse(loaded.model.stiffness));
  assert(issparse(loaded.model.mass));
  assert(isequal(loaded.model.grid.cells, model.grid.cells));
  assert(norm(loaded.model.stiffness - model.stiffness, 1) == 0);
  assert(norm(loaded.model.mass - model.mass, 1) == 0);
  assert(isequal(loaded.model.fields, model.fields));
  assert(strcmp(loaded.model.metadata.solver, 'stationary'));

  clear cleanup_dir;
end

function test_runner_primitives()
  original_pwd = pwd();
  original_path = path();
  original_system_path = getenv('PATH');
  original_figure_visibility = get(0, 'defaultfigurevisible');
  env_name = 'OCTAVE_RUNTIME_CONTRACT_STATE';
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

  probe_file = fullfile(work_dir, 'octave_runtime_contract_path_probe.m');
  fid = fopen(probe_file, 'w');
  assert(fid >= 0);
  fprintf(fid, 'function value = octave_runtime_contract_path_probe()\n');
  fprintf(fid, '  value = ''path-ok'';\n');
  fprintf(fid, 'end\n');
  fclose(fid);
  addpath(work_dir, '-begin');
  assert(strcmp(octave_runtime_contract_path_probe(), 'path-ok'));

  diary_file = fullfile(work_dir, 'runner diary.log');
  diary(diary_file);
  fprintf('OCTAVE_RUNTIME_DIARY_SENTINEL\n');
  diary('off');
  diary_text = fileread(diary_file);
  assert(~isempty(strfind(diary_text, 'OCTAVE_RUNTIME_DIARY_SENTINEL')));

  report = struct();
  report.run_id = 'runner-contract';
  report.counts = struct('passed', 2, 'failed', 0, 'skipped', 1);
  report.tests = {'stationary', 'transient', 'skip'};
  encoded = jsonencode(report);
  report_file = fullfile(work_dir, 'runner report.json');
  fid = fopen(report_file, 'w');
  assert(fid >= 0);
  written = fwrite(fid, encoded, 'char');
  fclose(fid);
  assert(written == numel(encoded));
  decoded = jsondecode(fileread(report_file));
  assert(strcmp(decoded.run_id, report.run_id));
  assert(decoded.counts.passed == 2);
  assert(decoded.counts.failed == 0);

  clear('octave_runtime_contract_path_probe');
  clear cleanup_state;

  assert(strcmp(pwd(), original_pwd));
  assert(strcmp(path(), original_path));
  assert(strcmp(getenv('PATH'), original_system_path));
  assert(strcmp(get(0, 'defaultfigurevisible'), original_figure_visibility));
  assert(strcmp(getenv(env_name), original_env));
  restored_warning = warning('query', warning_id);
  assert(strcmp(restored_warning.state, original_warning.state));

  if strcmp(getenv('OCTAVE_RUNTIME_EXPECT_LD_LIBRARY_PATH_ISOLATION'), '1')
    assert(isunix() && ~ismac());
    assert(isempty(getenv('LD_LIBRARY_PATH')));
  end

  clear cleanup_dir;
end

function test_external_process()
  work_dir = make_temp_dir();
  cleanup_dir = onCleanup(@() remove_temp_dir(work_dir));
  argument = 'argument with spaces';

  if ispc()
    helper = fullfile(work_dir, 'helper with spaces.cmd');
    fid = fopen(helper, 'w');
    assert(fid >= 0);
    fprintf(fid, '@echo off\r\n');
    fprintf(fid, 'if "%%~1"=="fail" exit /b 7\r\n');
    fprintf(fid, 'echo OCTAVE_RUNTIME_HELPER_OK:%%~1\r\n');
    fprintf(fid, 'exit /b 0\r\n');
    fclose(fid);
    success_command = sprintf('cmd /d /s /c ""%s" "%s""', helper, argument);
    failure_command = sprintf('cmd /d /s /c ""%s" "fail""', helper);
  else
    helper = fullfile(work_dir, 'helper with spaces.sh');
    fid = fopen(helper, 'w');
    assert(fid >= 0);
    fprintf(fid, '#!/bin/sh\n');
    fprintf(fid, 'if [ "$1" = "fail" ]; then exit 7; fi\n');
    fprintf(fid, 'printf "OCTAVE_RUNTIME_HELPER_OK:%%s\\n" "$1"\n');
    fclose(fid);
    success_command = sprintf('/bin/sh "%s" "%s"', helper, argument);
    failure_command = sprintf('/bin/sh "%s" "fail"', helper);
  end

  [status, output] = system(success_command);
  assert(status == 0);
  assert(~isempty(strfind(output, ['OCTAVE_RUNTIME_HELPER_OK:', argument])));

  [status, ~] = system(failure_command);
  assert(status ~= 0);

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
  work_dir = [tempname(), ' application contract'];
  [created, message] = mkdir(work_dir);
  assert(created, message);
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
