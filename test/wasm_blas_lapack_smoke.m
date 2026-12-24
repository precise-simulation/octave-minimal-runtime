function result = wasm_blas_lapack_smoke()
  % Octave-level acceptance fixture for the qualified BLAS/LAPACK ABI.
  % Run this when the experimental Octave WASM interpreter is available.
  A = [3, 1; 1, 2];
  b = [9; 8];
  x = A \ b;
  assert(norm(x - [2; 3]) < 1e-12);

  S = [2, 1; 1, 2];
  lambda = sort(eig(S));
  assert(norm(lambda - [1; 3]) < 1e-10);

  C = chol([4, 2; 2, 3]);
  assert(norm(C' * C - [4, 2; 2, 3], "fro") < 1e-12);

  product = [1, 2; 3, 4] * [1; 1];
  assert(norm(product - [3; 7]) < 1e-12);
  result = struct("backslash", true, "eig", true, "chol", true, "mtimes", true);
end
