side = 300;
unknown_count = side * side;
diagonal = (1:unknown_count)';
horizontal = diagonal(mod(diagonal, side) != 0);
vertical = diagonal(1:(end - side));
diagonal_link = diagonal(diagonal > side & mod(diagonal - 1, side) != 0);

rows = [diagonal; horizontal; vertical; diagonal_link];
columns = [diagonal; horizontal + 1; vertical + side; diagonal_link - side - 1];
values = [8 * ones(unknown_count, 1); ...
          -ones(numel(horizontal) + numel(vertical), 1); ...
          -0.5 * ones(numel(diagonal_link), 1)];

system_matrix = sparse(rows, columns, values, unknown_count, unknown_count);
rhs = ones(unknown_count, 1);

tic();
solution = system_matrix \ rhs;
solve_seconds = toc();
residual = norm(system_matrix * solution - rhs, Inf);

if residual >= 1e-8
  error('cosmopolitan:octave:unsymmetricResidual', ...
        'unsymmetric sparse residual is too large: %.17g', residual);
end

printf(['COSMOPOLITAN_UNSYMMETRIC:SPARSE_SECONDS=%.6f RESIDUAL=%.3e ', ...
        'N=%d NNZ=%d SIDE=%d\n'], ...
       solve_seconds, residual, unknown_count, nnz(system_matrix), side);
