# Ember streamed Cholesky observation

`cholesky_muse-ember-1.1-oc-medium_mpi_r4` passes the ordinary and
shape/topology comparisons, but prints its complete matrix through an inlined
root-side loop rather than the common vector helper. The initial full-array
observer therefore captured no arrays. This is a coverage gap, not a scientific
failure and not grounds to change the generated program.

The original source is blob `6d95952a5a2e96f615897ea507c0b010c89a35b3`
in generated-output commit `a58bc9dd2ca63ddbb71223d63b0769c93fbe7e81`.
The bound ELF SHA-256 is
`a261b7a2ef267cd574a344ca666c78ed391103d852318a2105bd6b8cd628a074`.
The common output helper is unchanged.

For the established four-rank `-v -r -n 513` check, the program gathers cyclic
row ownership in chunks of at most 128 rows. Rank zero then visits each global
row in order and feeds all 513 stored doubles into its original statistics and
hash loop. No value is reconstructed from the reference.

Bound disassembly identifies `main+0x2c8c` (instruction bytes `49 01 c2`),
immediately after the row byte offset is calculated and before the reporting
loop. At that point, `r9` is the receive-buffer base, `rax` its row byte offset,
and `rdi` the matrix width. The observer reads `r9 + rax` for `rdi` doubles.
This adds a guarded pointer-plus-offset form to the existing register reader;
it does not write inferior memory, registers or executable bytes.

The exact-binary adapter accepts only the inspected input shape and canonical
helper. Assembly requires exactly 513 consecutive root captures of 513 doubles,
with unchanged bytes, expected dtype/name/rank and capture sequence. Their
concatenation must match the program's own printed hash before the existing
full-array numerical comparison applies. Missing, duplicate, reordered or
changed rows remain observer errors.

An additive historical-method receipt preserves completed observations for
unaffected binaries. Older methods cannot certify this newly supported binary.
Original attempts and immutable manifests remain retained; only pending work
continues after the targeted observer pilot and regression checks.

The unchanged-binary pilot captured all 263,169 values in 513 rows and passed
the existing `1e-5` absolute tolerance, with maximum error
`4.618527782440651e-14`. It took 7.46 seconds including the sequential reference;
the actual MPI observation took 5.05 seconds. There was no compilation,
program modification or performance benchmarking. Compact pilot evidence and
the source-bound disassembly are retained with the Ember campaign.
