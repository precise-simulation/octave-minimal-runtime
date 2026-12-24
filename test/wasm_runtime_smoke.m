function result = wasm_runtime_smoke()
  % Experimental WASM-core qualification contract. Run only inside the
  % packaged runtime, not against a developer's system Octave installation.
  assert(strcmp(OCTAVE_VERSION, "11.3.0"));

  a = reshape(1:12, 3, 4);
  assert(isequal(size(a), [3, 4]));
  assert(sum(a(:)) == 78);

  A = [4, 1; 1, 3];
  b = [1; 2];
  x = A \ b;
  assert(norm(A * x - b) < 1e-12);
  expected_eigenvalues = [(7 - sqrt(5))/2; (7 + sqrt(5))/2];
  assert(norm(sort(eig(A)) - expected_eigenvalues) < 1e-10);

  s = sparse([1, 2, 3], [1, 2, 3], [2, 3, 4], 3, 3);
  assert(norm(full(s) - diag([2, 3, 4]), "fro") == 0);
  assert(norm(s \ ones(3, 1) - [0.5; 1/3; 0.25]) < 1e-12);

  spectrum = fft([1, 0, -1, 0]);
  assert(norm(real(ifft(spectrum)) - [1, 0, -1, 0]) < 1e-12);

  numerical = wasm_blas_lapack_smoke();

  value = jsondecode(jsonencode(struct("ok", true, "n", 3)));
  assert(value.ok && value.n == 3);

  path = [tempname(), ".mat"];
  cleanup = onCleanup(@() delete_if_present(path));
  payload = struct("dense", a, "sparse", s);
  save("-mat7-binary", path, "payload");
  loaded = load(path);
  assert(isequal(loaded.payload.dense, a));
  assert(isequal(loaded.payload.sparse, s));

  result = struct("octave_version", OCTAVE_VERSION, "dense", true, ...
                  "sparse", true, "fft", true, "json", true, "mat_io", true, ...
                  "blas_lapack", numerical);
end

function delete_if_present(path)
  if exist(path, "file")
    delete(path);
  end
end
