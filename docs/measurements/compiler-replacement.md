# 2026-12-28, replacing the G compiler, executable bytes

[M5 Max Garden VM](README.md#november-2026-mac-setups), EL0, Mac
target. One build per stage, comparing complete binaries. No timings.

## Minimal VM

At `a26529f2e` I started with the C-built `/batch` (1,813,364 bytes).
Each row built two programs from the same minimal tree in a fresh VM
with one vCPU, 2 GiB of memory and an empty disk. Only the batch
program became the next VM's `/batch`. The other output is the entry
for an installed compiler job. It takes a different argument.

| Source | Batch bytes | Job bytes | Compared with earlier output |
|---|---:|---:|---|
| Original 1 | 2,151,076 | 2,125,188 | First native pair |
| Original 2 | 2,151,076 | 2,125,188 | Both identical to original 1 |
| Edit 1 | 2,151,124 | 2,125,236 | Built by original 2 |
| Edit 2 | 2,151,124 | 2,125,236 | Both changed from edit 1 |
| Edit 3 | 2,151,124 | 2,125,236 | Both identical to edit 2 |
| Restore 1 | 2,151,076 | 2,125,188 | Built by edit 3 |
| Restore 2 | 2,151,076 | 2,125,188 | Both identical to original 1 |

To repeat, run `gmake native-seed`. Copy `_build/native/seed/src`,
following symlinks, and apply the [MOVZ change for 42](../../tests/compiler/selfhost.py)
to `sys/compiler/arm64.g` in the copy. Use the original directory for
the first two and last two builds and the copy for the middle three.
For each row use a fresh output directory.

```sh
python3 tools/native-build.py --jobs 1 --image "$image" --tree "$tree" \
    --out "$out" batch.main sys.compiler.guest.compile_job
```

Start with `_build/native/seed/image.cpio`. For each next image use
[`image` in batch.py](../../tests/compiler/batch.py) to replace the
batch binary in the listing with the preceding `$out/batch.main.bin`.
Compare both files with `cmp`. The C host freezer, foundation, runtime
and support objects stayed in place. The run did not test distribution
of a pin or a clean build with the emitter removed.

## Restored worker as an independent program

I started the restored worker in a separate four-vCPU VM with a
disposable copy of the development store. I replaced `/batch` in the
minimal image with a C fixture parent and the restored worker. No
shared directory or Source process participated. The parent used
the child protocol below. The worker reproduced its own 2,125,188
bytes with SHA-256
`9850a4de36c96918186a2bc7438f34fd4532f3c1e1136ab856d24bb9ab32cdb9`.
The [freezer](https://github.com/playbit/garden/blob/f76e75167/tools/compiler/freeze.c) produced identical
2,802,997-byte records including its status and length from the
minimal seed tree and the full tree.

Bedrock reported two new Spaces and zero commits across the run.
This does not establish the storage cost of repeated jobs. Check
that separately during [Source integration](../source-build.md#selecting-the-compiler).

## Earlier upgrade and child protocol

On Dec 27, before the minimal VM landed, I used the existing image
and target inputs from `5f0aaab5d` with four vCPUs and 2 GiB. I
followed the [source rebuild](native-rebuild.md) with
`tests.compiler.scan.main`. A native build of that revision
(2,089,236 bytes) compiled the source at `e03eeb59b`. Successive
builds took 2,091,140, 2,118,772 and 2,118,772 bytes. The last two
matched and produced identical Hello and `sys.compiler.guest.compile_job`
binaries. This uses the test driver to produce the worker.

I then started the worker itself. The host snapshot tool's `--source`
output for the worker was identical (2,754,200 bytes) with the full
tree and with just `prelude.g`, `std.g`, `std/mailbox.g`, `std/base58.g`
and `sys/compiler/`. The batch entry also needs its own source and
`std/cell.g`.

A disposable C parent selected the worker with
[`--fixture`](../../tools/selection.py). It used `CELL_SPAWN` with the
worker's code and boot keys, the [Source job](../../apps/source_native.h)
payload, read-only input and a reply writer. The input used the worker's
own frozen root and records, application kind 1, writer 0, the same
target, runtime page and ordered objects. The parent checked the
read-only result, exact length, digest and successful child exit.
The worker reproduced its own 2,089,876 bytes with SHA-256
`2c5a2ee2294a9efe491240af9233ff3f613a10f6a5c00e4085ae1dc3ae7e9758`.
This fixture did not exercise installed grants, cache admission or
storage lifetime across jobs.
