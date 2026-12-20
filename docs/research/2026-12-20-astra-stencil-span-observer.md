# Observing Astra 6.3's stencil result by span

The full-array check stopped before classifying
`stencil3d_gpt-6.3-astra-medium_omp_r3` in batch `20261219-150532`.
The original [stencil source](https://github.com/PeterTh/llm-eval-generated/blob/e571930ccc0ec4192ca2ac8179850f063e795ad4/20261219-150532/stencil3d_gpt-6.3-astra-medium_omp_r3/stencil3d/stencil3d.cpp)
passes the complete final grid (chosen by iteration parity) as a dynamic
`std::span<const double>` to `print_results_range`. Its
[output helper](https://github.com/PeterTh/llm-eval-generated/blob/e571930ccc0ec4192ca2ac8179850f063e795ad4/20261219-150532/stencil3d_gpt-6.3-astra-medium_omp_r3/common/results_output.hpp)
generalizes the vector interface, preserving Kahan summation, statistics,
hashing, and printed output. No numerical or validation rule changed.

The new adapter entry pairs only the reviewed helper and exact symbol:

- Helper SHA-256: `e19a9c615365d0a3c67e980a3b2bfe2d21c3a3ecd806a47e55441a86758130ad`
- Symbol: `_Z19print_results_rangeISt4spanIKdLm18446744073709551615EEEvRKT_PKc`
- Validation binary SHA-256: `8c04e2ab888d1ce3538eed0f1d3697c4156d6525645d23221077a27556149080`

The bound x86-64 executable calls the function at 0x18ad. At entry 0x2420
the argument in RDI points to a two-word span (data pointer at offset 0,
element count at offset 8), and RSI supplies the name. The existing
`span_reference` observer already reads this layout. No instruction offset
is used for selection. Other helpers, element types and compiler clones
do not match this entry.

A read-only pilot on the original validation binary and reference captured
one `Grid` of 65 × 61 × 67 doubles after 21 iterations: 265,655 values,
zero mismatches, maximum absolute error 0. No program, executable,
benchmark or reference input was changed. The 197 complete validations
preceding this stop remain reusable: none used the new helper.
