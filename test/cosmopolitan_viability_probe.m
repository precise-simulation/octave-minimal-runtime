side = 300;
unknown_count = side * side;
diagonal = (1:unknown_count)';
horizontal = diagonal(mod(diagonal, side) != 0);
vertical = diagonal(1:(end - side));

rows = [diagonal; horizontal; horizontal + 1; vertical; vertical + side];
columns = [diagonal; horizontal + 1; horizontal; vertical + side; vertical];
values = [4 * ones(unknown_count, 1); ...
          -ones(2 * numel(horizontal) + 2 * numel(vertical), 1)];

system_matrix = sparse(rows, columns, values, unknown_count, unknown_count);
rhs = ones(unknown_count, 1);

tic();
solution = system_matrix \ rhs;
solve_seconds = toc();
residual = norm(system_matrix * solution - rhs, Inf);

if residual >= 1e-8
  error('cosmopolitan:octave:viabilityResidual', ...
        'sparse viability residual is too large: %.17g', residual);
end

printf(['COSMOPOLITAN_VIABILITY:SPARSE_SECONDS=%.6f RESIDUAL=%.3e ', ...
        'N=%d NNZ=%d SIDE=%d\n'], ...
       solve_seconds, residual, unknown_count, nnz(system_matrix), side);
