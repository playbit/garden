# 2026-12-17, native G, common code before relocation

[Milestone 14, A9](../lang_plan.md#share-physical-pages-where-it-pays) ·
[Design and plan](../shared-code.md) · [Probe](../../tools/executable-pages/native.py)

**Can the linker create identical pages where the final binaries have
none?** Yes, for one group selected with all three inputs in hand.
The probe produced the same 77,824 bytes from each input and decoded
every relocated call and address pair back to its intended target.
No cell ran this layout. There is no measurement of RAM saved, launch
latency or call overhead.

## Inputs

One static sample of existing native compiler suite artifacts from
`codex/native-ssa-n6-n7` on Apple silicon, macOS 27.2, 16 KiB host pages.
Use 4 KiB as the Garden mapping unit, as in the
[earlier census](executable-pages.md#what-already-shares). No VM, kernel
or nesting enters this comparison. The native encoder produced the G
objects. The suite's host linker produced the map and flat image used
for the final-byte comparison. The probe performs its own experimental
layout. It does not exercise the G flat linker.

| Program | Generated functions | Instruction bytes | Relocation records | Whole pages in immutable prefix |
|---|---:|---:|---:|---:|
| Sketch | 293 | 289,736 | 11,196 | 134 |
| Home | 1,641 | 1,509,012 | 63,372 | 460 |
| UI Gallery | 588 | 533,560 | 22,403 | 194 |
| Total | 2,522 | 2,332,308 | 96,971 | 788 |

These artifacts were refreshed during the investigation. Discarded
intermediate comparisons include a mismatched object and image that
failed a consistency check. The completed set below gave identical
results on repeat. Its exact build commit was not recorded. These SHA-256
digests identify the inputs independently of later branch changes.

| Program | Native object | Flat binary |
|---|---|---|
| Sketch | `3d5c5e890544b6e872b12e76cfdb1e3b20372ea581e0d57c78934d769b6bec08` | `157ba041e7f34caa787fe986551fb95e12141bc95fc5ff8e93c980cde897864f` |
| Home | `d972b1e9fe9306623e4e84c5499791633f9740365a4bcb4abf1b2f62237b767f` | `387b402e29df8329715482f4ba6ae7108be32ae1b693c0f5f153188cb9db2950` |
| UI Gallery | `132510a59e49f9bc5371454cc16619c89240d76db7f7492f9f4926dafaada819` | `d6d7413e4e6d004635d58471e332feeae2d662213f89f6ad4d372ecd73ccfed4` |

## What matched

Count complete generated G function bodies, excluding literal storage
and linked support objects. For each distinct key subtract the largest
count in any one program from the sum of all three counts. A function
appearing once per program contributes two surplus copies. The final
column takes the minimum count across all three and gives its byte size.
The rows are separate comparisons and overlap.

| Comparison | Surplus copies | Surplus instruction bytes | Bytes common to all three, one copy |
|---|---:|---:|---:|
| Raw bodies before applying relocations | 710 | 594,584 | 213,424 |
| Match calls recursively and allow diagnostic names | 243 | 195,936 | 84,012 |
| Match calls recursively and exclude all data references | 56 | 21,836 | 9,400 |
| No relocations | 39 | 4,152 | 1,760 |
| Exact bodies after linking | 40 | 4,432 | 1,760 |

Separately compare every full page below `SYS_BINARY_SHARED` rounded
down to 4 KiB, including support code and read-only data. **Zero of
788 pages matched across programs.** These are file offsets. The
[16-program census](executable-pages.md#live-samples) used different
programs, the C backend and guest frame numbers.

Raw instruction templates can match with entirely different callees.
For a stricter comparison, include each call site's position and its
callee's signature recursively. Match undefined SDK calls by symbol
name. For the diagnostic variant, recognize the short
[`app_failure` sequence](https://github.com/playbit/garden/blob/be30376cb1bff81ec09a84b013f20e3a8216d1ed/src/sys/compiler/arm64.g#L438-L453)
and compare the referenced name bytes and relocation sites. Reject
other data references, including globals and taken function addresses.
This distinguishes several common cases without checking source
identity, incoming references, calling conventions or SDK behavior.

## Reconstructing a common range

1. Start with the 103 matches present in all three under the diagnostic
   comparison. Keep signatures occurring exactly once per program.
   Repeatedly drop any caller whose internal target left the set.
   **90 functions remain.**
2. Lay them out in Sketch order. Append distinct diagnostic names in
   byte order. Give seven SDK stubs consecutive four-byte slots starting
   one page before the group, in symbol order. The targets are
   `app_borrow`, `app_claim_push`, `app_failure`, `app_range`,
   `app_unpack`, `memmove` and `memset`.
3. Starting from each object's own instructions and relocation records,
   encode `BL` and `ADRP` + `ADD`. Decode the new immediates, check
   each callee or stub position and verify every name and its length.
   Compare the three complete buffers byte for byte.

The common range held 73,524 instruction bytes, 442 name bytes and
3,858 padding bytes. All three 19-page buffers had SHA-256
`3e08eacf4792570e2bcfbe594373069179a5b4f7caa33d6454de2999107c1f44`.

Only the **positions** of the stubs were simulated. The probe emitted
neither the stubs nor the surrounding programs. It left incoming calls
untouched. A real link must redirect those calls, verify both branch
legs and account for private pages, changed packing and backing lifetime.
The group was chosen jointly. Its size says nothing about how often
separate builds will choose the same boundaries.

## Reproduce

Use the [native compiler suite](https://github.com/playbit/garden/blob/be30376cb1bff81ec09a84b013f20e3a8216d1ed/docs/running.md#native-g-compiler)
through `tests/compiler/program.py` in a checkout containing that compiler.
Wait for the suite to finish. It writes the `.o`, `.map` and `.bin` files
for `src.sketch.main`, `src.sys.home.main` and `src.sys.ui_gallery.main`.
The probe expects the [test object's section order](https://github.com/playbit/garden/blob/be30376cb1bff81ec09a84b013f20e3a8216d1ed/src/sys/compiler/arm64/object.g#L142-L243).
From the checkout containing the probe, set `suite` to the directory
holding the completed outputs if the compiler is in a separate worktree.

```sh
probe="$PWD/tools/executable-pages/native.py"
suite=_build/native/suite
(cd "$suite" && python3 -B "$probe")
```

Check the input hashes before comparing counts. A changed compiler,
source tree or SDK can give a different population. Record that as a
new sample.
