# 2026-12-16, bound function identity in G

Local prototype on Garden `160cac0f`, December 16, 2026. Milestones 12 and
13, [source identity in G](../lang.md#source-identity) and
[bound source](../source.md#sharing-source-by-hash).

The [test creator](../../tests/sourceof.py)
encodes and decodes the real 33-byte session prefix and prints its entry.
It exercises selection without a filesystem or Source connection.

```g
fn create -> std.session.Prefix = std.session.Prefix { std.session.VERSION, sourceof open_file }
```

```mermaid
flowchart LR
  H["helper and attached comment"] -->|bound dependency| F["open_file"]
  F -->|group or member digest| S["sourceof open_file"]
  S -->|32 bytes| C["Creator code hash"]
  S -->|identical bytes| P["Session prefix"]
  F -->|checked code hash| G["prog open_file"]
```

## What the compiler does

The ordinary resolver binds the operand and records it in the stored source
closure. Executable reach excludes this edge. The target alone introduces
no child build, initializer, or target body in the creator. Selecting a
source identity does not establish that the target builds or accepts a grant.

The [source walk](../../lang/source.c) verifies graph and shared inputs
with `graph_source_store`. While the verified model is live, use its entry
by full name. The graph's temporary component tables overlap later passes.
A fresh parse clears the model pointer, including when the guest renders
short files into the model's space for compilation.

For a directory or reparsed files, resolve the requested source closures
with the same implicit edges, sorted names, canonical stored text, component
walk, group writer and member selectors. Read the result with
`graph_source_id`. The source still spells `sourceof` throughout hashing.
Store each result in the checker's folded constants. The [code hasher](../../lang/hash.c)
writes tag 49 and these bytes before cache lookup. The [emitter](../../lang/ccall.c)
copies the same bytes into an ordinary fixed array. No parser, stored format,
program representation, runtime, grant, pin or syscall changes.

## Checks

Run `gmake` then `python3 tests/sourceof.py --guest` on the Mac. Omitting
`--guest` runs the directory and graph cases alone.

- Directory and graph code hashes matched, including a self-reference and
  both members of a mutual reference. Building only the left function
  embedded the right member's selector. The oracle is the first digest of
  `lang graph STORE hash WHERE NAME`. The first directory digest covers text.
- Both before and after an attached helper comment edit the directory and
  guest graph binaries matched byte for byte. The opener's bound digest
  and the creator's code hash changed. The opener and a separate `prog`
  consumer kept their code hashes. The old cached creator still printed
  the old entry after the ref advanced.
- An unrelated edit reused the creator. Moving the opener while keeping
  the bare name changed its source and the creator's code, preserving the
  opener and `prog` code hashes. Renaming the function changed all four.
- A third revision existed only in an edit session. Its directory and graph
  code hashes matched. After installing the closure, dropping the session
  and reverting the directory, starting by that code hash took one build
  and printed the exact third opener digest. This tested local replay,
  without a network transfer.
- Runtime values, builtin operands and extra arguments were rejected.
  An old compiler's graph with a function named `sourceof` retained its
  source and code hashes and emitted identical C. An unfinished reference
  to a unit called `sourceof` retained its full spelling and tree root.
  Existing binary digest emission was also checked.
- Full build with warnings as errors, 1,172 language checks, graph tests
  with sanitizers, the 8,726-definition source check and guest Hello
  passed. Hello exited 0 with 1,111 ns synchronous and 5 ns batched.

## Cost

Apple silicon arm64, Darwin 27.2.0, 16 KiB host pages, local Mac VM.
Host times include fresh `lang build` processes reading a copy of `src`
with all three fixtures. One warmup, then 31 shuffled rounds, output
discarded. RSS is the median process peak from `wait4`. Flat binaries use
the same Garden SDK backend. The prog row converts the program bytes with
`encode` and `decode` for a size comparison only. Those bytes cannot
select the source revision.

| Header entry | Host median ms (quartiles) | Peak RSS bytes | C bytes | Binary bytes |
|---|---:|---:|---:|---:|
| Zero array, original compiler | 48.22 (47.90–48.77) | 56,360,960 | 151,561 | 61,612 |
| Zero array, prototype | 47.99 (47.37–48.60) | 56,344,576 | 151,561 | 61,612 |
| `sourceof open_file` | 48.57 (48.07–49.10) | 56,885,248 | 151,734 | 61,644 |
| Converted `prog open_file` | 48.96 (48.34–49.73) | 56,377,344 | 152,881 | 61,900 |

Two fresh disposable profiles. Each first export missed once. Each warm
number is the median of seven `garden src build` calls including CLI,
graph lookup and export. Count backend jobs in the guest console.

| Header entry | First ms, runs 1 / 2 | Warm ms, runs 1 / 2 | Warm jobs |
|---|---:|---:|---:|
| Zero array | 831.70 / 912.44 | 165.66 / 172.01 | 0 |
| `sourceof` | 841.81 / 825.02 | 167.45 / 163.32 | 0 |
| Converted `prog` | 810.36 / 883.39 | 166.02 / 172.61 | 0 |
| Unrelated edit | 164.78 / 169.76 | 166.18 / 166.61 | 0 |
| Attached comment edit | 837.21 / 827.18 | 166.00 / 166.19 | 0 |

The unrelated edit also took zero jobs on the first export. The comment
edit took one. The samples do not establish a speed difference.

- Compiler diff across 13 files adds 207 lines and removes 52. Most new
  logic is in the source walk. The checker and unit each grew by 8 bytes.
  The call node uses two existing fields.
- The directory walk borrows 11,581,288 bytes within the existing pass
  arena, below even the 12,410,080-byte check workspace. Actual median
  peak RSS grew by 528 KiB over the zero array. Only builds with a reached
  site clear the source node prefix and walk its target dependencies.
  There is no second 2 MiB digest table. Hello without the expression
  measured 48.77 ms before and 48.52 ms after in 15 rounds.
- Each site uses four existing 64-bit constant slots through executable
  rechecks. That shares the 65,536-slot limit with record constants.
  The production test on `c0bfe238` plus this change fits 16,384 sites
  alone or 16,383 with four record fields. One more site or a fifth
  field respectively fails compilation with a limit diagnostic.
- The graph model test transfers the creator to a fresh store, drops
  independent pins for a singleton and a recursive member, collects and
  reopens the store. It checks the target bytes and emitted digests
  without a separate launch pin, then releases the creator.

## Production compiler on c0bfe238

The functions-only change added 209 implementation lines and removed 53.
Admitting a named type changed the guard, diagnostic and comment, adding
five lines and removing three. The shared closure test now also selects
a declaration. The host test checks that a comment on the declaration
changes the consumer's code hash while preserving layout.

With both changes, the creator still emitted 61,644 bytes. On a fresh VM
its first build took 789.90 ms, with a 159.06 ms median for seven warm
exports. An unrelated edit took 156.35 ms and no backend job. An attached
comment edit took 797.97 ms and one job. Subsequent exports in both cases
took zero jobs.

## New Drawing prototype

Built isolated copies of [PR #374](https://github.com/playbit/garden/pull/374)
at `cebfc4d6`. Host times are medians of 15 interleaved directory builds of
`sys.home.drawings.main`. The later VM run below uses the merged Home.

| Version | Host ms | C bytes | Binary bytes |
|---|---:|---:|---:|
| PR head | 180.10 | 11,143,843 | 2,352,260 |
| Function identity | 182.48 | 11,132,228 | 2,347,820 |
| Also use declaration identity | 183.63 | 11,131,447 | 2,347,612 |

Using `sourceof sketch.window.main` removed 36 G lines and added 7 across
drawings, files and real in that trial.

The separate type experiment changed a guard and a diagnostic, adding
three compiler lines and removing two. `sourceof std.open_file.OpenFile`
matched `ab92698d3d441b0018f8c146e7fc24083f65eddc2362e7e724579f7dce4676c0`
at both checks. Two same-shaped declarations shared a structural code hash
and produced different source bytes. Removing the handwritten hex constant
and two conversions saved another five net lines and 208 binary bytes.
No additional hashing algorithm or workspace was needed. The choice to
follow the compiled protocol automatically replaces a manual review point.
The lookalike refusal remains part of the VM test.

## Home with the production compiler

Compared the [drawings launcher](../../src/sys/home/drawings.g) before
and after removing the moving-name query, code comparison, saved pair and
handwritten protocol identity. Both use compiler `3ada8e23` on the same Mac.
One warmup per tree, then 15 pairs of `lang build DIR sys.home.drawings.main`
in randomized order. Times include reading the directory and emitting C to
the null device. Sizes are the normal Makefile outputs.

| Launcher | Median ms (quartiles) | C bytes | Flat binary bytes |
|---|---:|---:|---:|
| Before | 174.60 (174.00–175.56) | 11,164,789 | 2,354,348 |
| After | 176.45 (176.07–176.58) | 11,152,626 | 2,349,620 |

The change removed 53 G lines and added 16. The executable shrank by
4,728 bytes. The median build took 1.85 ms longer in this run. The
[Home walkthrough](../../tests/home-drawings.py) produced 17 byte-identical
screenshots before and after. The revised test also moves the ref to a
different source revision with the same code before the first creation.
The old launcher failed the retention assertion and the new one passed.
Both VM boots used the existing executable preloads with networking off.
