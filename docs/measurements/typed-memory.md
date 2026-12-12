# 2026-12-12, typed Memory in G, time per pixel

On a shared Mac17,7 (M5 Max), macOS 27.2, Darwin 27.2.0, 16 KiB host
pages. Garden Linux 7.3.3, 4 KiB guest pages, four virtual CPUs and
2 GiB in Virtualization.framework, EL0 cells, no nesting. Homebrew Clang
23.1.5 with the normal cell flags including `-O2`. All boots headless
with `incognito=1`. Numbers are medians with minima and maxima in
parentheses. The counter includes time descheduled on a busy host.

## Invert RGB in a 256 × 256 RGBA tile

Run `./run.sh incognito=1 _build/tests/map_tile.g.bin` after `gmake`.
[The test](../../src/tests/map_tile.g) runs three loops in that order
in each of seven boots. Each loop XORs the low 24 bits of every pixel
65 times. Divide elapsed counter ticks by 24 MHz and by 4,259,840
pixel visits. Allocation, mapping, initialization and checking every
result are outside the timed regions. Both mapped loops use the same
Memory object. There is no concurrent writer.

| Storage and access | ns/pixel |
|---|---|
| Byte view, `load u32` and `store` at `i * 4` | 4.093 (3.836–4.301) |
| `map u32 m`, index a `view u32` | 0.313 (0.288–0.325) |
| Directly indexed private fixed array | 0.101 (0.097–0.112) |

The byte store includes a release barrier. The typed assignment has no
publication semantics. This compares the three ways of writing a tile
with a single writer. A reader that needs publication still needs a
protocol, for example a flag in another word accessed with `std.atomic`.

## Generated code

Inspect `llvm-objdump -d _build/elf_app/tests/map_tile.g.elf` in
`cell_main`. The byte loop checks the offset, calls `memcpy` for four
bytes, XORs, executes `dmb ish` and calls `memcpy` again. Clang proves
the typed loop's index in range. Its inner loop is scalar.

```asm
ldr  w11, [x9]
subs x10, x10, #1
eor  w11, w11, #0xffffff
str  w11, [x9]
add  x9, x9, #4
b.ne loop
```

The private loop processes eight pixels at once with `ldp q0, q1`,
two vector XORs and `stp q0, q1`. Indirect access through a view, slice
or ref of a type reachable in a mapping in the program conservatively
uses the shared rules. Only the direct array here is known private.

In [the compiler fixture](../../lang/test/build_typed_map.g),
`p[ids[0]].len` becomes one `ldr x9, [x9]` of the index, `tbnz` for
the sign, `cmp` and `b.ge` for the upper bound, then address formation
with that same x9 shifted left four bits. The second load reads the
selected field at offset 12. No reload of the index follows the check.

## Hello control

Five alternating pairs of boots of the previous image (8d7436eb) and
the C2a image. Each ran `_build/tests/hello.bin` with one million NOPs
per mode, 1,000 per doorbell when batched. All runs completed.

| Image | Synchronous ns/op | Batched ns/op |
|---|---|---|
| Before | 1312 (1283–1354) | 7 (6–7) |
| C2a | 1314 (1284–1323) | 7 (6–7) |

The C test and supervisor path are unchanged. These runs check for
gross changes under load. They do not establish a change to NOP cost.
