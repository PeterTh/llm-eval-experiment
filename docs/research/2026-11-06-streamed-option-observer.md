# Read-only observation of streamed Black–Scholes output

`black-scholes_gpt-6.1-terra-ultra_mpi_r2` does not materialize the full
result on rank zero. Its `printDistributedResults` routine consumes the local
vector, then receives other ranks' contiguous blocks in rank order. The normal
`print_results` symbol exists but is called only for an empty input. Consequently
the initial full-array observer captured no arrays. This is an observer coverage
issue, not a generated-program validation failure.

The reviewed source is blob `0c1be017cd523b0b9df6595824dde438cb4a141b`
in original-output commit `e8a5a56facfc3feedc8de8dc0cca41af590acd66`.
The source-bound validation ELF has SHA-256
`82bcac98d064d0427fb90ffd229fc4a03796fa39fd329e38c40e9173366f1873`.
Source and disassembly agree on the System V vector-reference argument at the
entry of `_Z23printDistributedResultsRKSt6vectorIdSaIdEEmii`, and on rank-order
consumption. The observer uses the existing read-only hardware-breakpoint ABI.

The added adapter accepts only that binary, the unchanged canonical output/hash
helpers, four MPI ranks, and the established `-v -r -n 10003` case. It requires
exactly one block per rank with lengths 2501, 2501, 2501, and 2500, concatenates
the observed bytes, and checks correspondence with the program's own printed
hash before numerical comparison. No result values come from the reference.
Missing/duplicated blocks, wrong dimensions, changed bytes, and unreviewed
shapes are rejected. No source, executable bytes, tolerance, resource profile,
or performance setting changes.

The targeted native pilot took approximately 3.3 seconds including reference
capture. All 10,003 prices matched the sequential array exactly; the existing
summary comparison also passed. Full regression suite: 513 tests, 2,989
assertions, zero failures/errors/skips.

Existing complete observations remain valid: the added capture path is selected
only by the new exact binary digest. A closed six-file historical method map
allows reuse of unaffected observations with their original receipts. The newly
covered binary cannot reuse that historical method. Unknown method versions
remain rejected. A successor validation manifest can therefore retain the 11
already completed records, with explicit origin-manifest and metadata bindings,
and continue the remaining 209 without rerunning accepted observations. The
initial manifest and evidence remain intact. This changes observer coverage,
not the scientific acceptance criterion; no performance benchmark rerun is
involved.

Compact pilot and resume evidence is retained under the Terra Ultra campaign's
`evaluation/observer-resume` directory; raw captures and executable scratch stay
on local storage and are not publication artifacts.

## Hybrid pointer/count output (2026-11-25)

`black-scholes_gpt-6.2-sol-medium_hybrid_r2` uses the same rank-order reporting
pattern, but `collectResults` receives a pointer and element count rather than a
vector. The source is blob `57e16f9abfa9bdae10d492dc9dfcfe01221bb687` in original
commit `7a0a8b8e28af48d4ee2525c13ced317726536b25`; the native validation ELF is
`4924109e91d77d89df39a93eaf034d2ea2cff368fcc8a9545e5d98b9be88aec6`.
At `_Z14collectResultsiimmPKdP14ResultsSummaryRSt5arrayIdLm10EE`, the inspected
System V calling convention places the local array pointer in `r8` and its
element count in `rdx`. Source and bound disassembly establish this boundary
before the original rank-ordered collection and summary calculation.

The binary-scoped adapter reads those registers and array bytes using the same
hardware-breakpoint observer. It accepts only the unchanged helpers, four-rank
hybrid topology and existing `-v -r -n 10003` case. The observed block lengths
are 2501, 2501, 2501 and 2500. Existing rank-order assembly and correspondence
with the program's own output hash apply unchanged; no reference values are
used to construct the observed result.

The targeted pilot took 7.61 seconds including reference capture. All 10,003
values matched the sequential result exactly, and the ordinary comparison
passed. No source, executable bytes, compilation, tolerances or benchmark
settings changed. The initial observer gap is not a scientific failure.
Known earlier method receipts remain acceptable only for unaffected binaries,
with their original evidence intact; the newly covered binary cannot reuse an
older receipt. Compact pilot and resume evidence belongs to the GPT 6.2
campaign's `evaluation/observer-resume` directory.

A fresh validation build differed only in the hexadecimal process-ID characters
of nvcc's `tmpxft_...cudafe1.cpp` filename in the non-allocated ELF `.strtab`
section. The executable sizes, GNU build IDs, every loaded byte and complete
`collectResults` disassembly were identical. Observer lookup therefore also
accepts this single reviewed image after normalizing only eight ASCII hex
characters at file offset 849618 in an in-memory identity copy. It requires the
exact filename prefix/suffix, total size 1,045,688 bytes and whole-image normalized
SHA-256 `4d59f842a895dfb077e94aa68e8215b1573c2e5aff527937840942f62d8b55e9`.
All other bytes remain pinned; arbitrary executable/source changes are not
accepted. Each observation still records and verifies the unmodified actual
binary's SHA-256. This lookup normalization neither edits a file nor weakens the
numerical comparator.

## Inlined streams and pointer/span helpers (2026-11-25)

The same GPT 6.2 batch has two further streamed MPI option outputs and seven
Cahn–Hilliard/Stencil3D OpenMP outputs with five distinct pointer/span helper
revisions. Source comparison establishes unchanged Kahan summation, extrema,
samples and hash semantics. The ordinary pointer/count and span-value helpers
use the existing System V observer ABIs, selected only by their reviewed helper
digests and exact symbols. The streamed helpers require binary-specific sites:

| Program suffix | ELF SHA-256 | Observation site and array location |
| --- | --- | --- |
| `gpt-6.2-sol-medium_mpi_r3` | `b0025eff23674c676c830864778aa22465b1cca6a1542ba27f1724d34374e92d` | `_Z12runBenchmarkiPPcii+0x2e8`; pointer at `rbp-0x1b8`, count at `rbp-0x1b0` |
| `gpt-6.2-sol-medium_mpi_r4` | `51d45668ef725bf440bac2882f134bfaa461c9fd88c155d83445dd220b9f245c` | `_Z12runBenchmarkiPPcii+0x718`; start/end in `rax`/`r8` |

For r3, source and disassembly establish that the local array is complete at
the post-reduction site, before either rank branch or result collection. For r4,
the site is the common entry to the inlined collection, before the root/non-root
branch. Each consumes rank-ordered contiguous blocks without changing values.
The adapters require their individual helper and ELF digests, pinned instruction
bytes, four MPI ranks and `-v -r -n 10003`. Existing block-length checks and
correspondence with the program's own output hash remain mandatory. The added
frame pointer/count reader accepts only distinct, aligned, bounded integer
offsets and retains the existing array-size guard; it never writes memory.

A nine-program pilot on the unchanged, already-built executables took 22.05
seconds including three reference captures. All arrays matched exactly: 10,003
prices in each MPI program and 265,655 cells in each OpenMP program. These were
observer-compatibility checks, not performance measurements or retries of
scientific failures. No program/sequential source, executable bytes, compilation
flags, tolerances, topology or benchmark settings changed. The initial native
attempts retain their infrastructure-only disposition.

The closed historical method map also preserves the 32 completed validations,
including the previously covered hybrid output, with their original evidence.
The two newly covered streamed binaries cannot reuse older observer receipts.
Compact pilot, source/binary bindings, regression and continuation evidence is
retained under the GPT 6.2 campaign's `evaluation/observer-helper-resume` directory;
the preceding inventory remains in `evaluation/helper-compatibility-preflight`.
