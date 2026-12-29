# 2026-12-29, building the compiler from a retained seed, seconds and bytes

**After an edit of the compiler, `gmake native-seed` takes 2.18 s at the
median. Through C it took 10.98 s.** A cold build takes 19.34 s instead of 21.82 s.
The seed is 2,857,984 bytes and two Macs made the same one.

## Setup

A Mac mini (M4 Pro, 14 cores, 48 GB, macOS 27.2, 16 KiB pages) with
Homebrew Clang and lld 23.1.5. EL0, Linux 7.3.3 with 4 KiB pages, no nesting,
one vCPU and 2,048 MiB. Other work kept the load average between 14 and 22.
"Through C" is main at `740955def`. "Seed" is that commit with this change.
Each had a clone of its own, with the pinned downloads in a local blob cache.

## Time

`gmake -j8 native-seed`, the two builds in alternating order. Cold is without
`_build`. The edit changes a string in `sys.compiler.guest.frozen`, a new
one each time. Medians and ranges in seconds.

| | Runs | Through C | Seed |
|---|---:|---:|---:|
| Cold | 3 | 21.82 (21.47–23.74) | 19.34 (18.97–19.80) |
| One edit of the compiler | 5 | 10.98 (10.64–11.65) | 2.18 (2.14–2.34) |
| Nothing changed | 5 | 0.06 (0.05–0.07) | 0.06 (0.05–0.09) |

## The first seed

At `740955def` on the M5 Max, `gmake native-seed` built `/batch` through C.
That compiled `batch.main` to 2,183,860 bytes, and the result compiled itself
to the same bytes. The seed is the minimal image with that `/batch`,
written with `gen_init_cpio -t 0` so that it holds no file times.

| | SHA-256 |
|---|---|
| Image | `b25ca6c7436737d8dc4f5a2c73a1b54d945db9d3acb4e6f0addd8b90deef5e6f` |
| `/batch` | `d0fd46eb889b95a689f1da45a0ced9cf6550b7172496b9660dacf5361578b21e` |

The mini repeated the steps from its own clone and got the same image.
To repeat them, check out `740955def` and run:

```sh
gmake native-seed
seed=_build/native/seed
python3 tools/native-build.py --tree $seed/src --out _build/first batch.main
sed "s# $seed/batch.bin # _build/first/batch.main.bin #" $seed/image.list > _build/first/list
_build/linux/gen_init_cpio -t 0 _build/first/list | shasum -a 256
```

## Without C and without a network

On the mini I put a trap at the start of `emit` in `lang/emit.c` in a new
clone, blocked the network with `sandbox-exec` and gave the build a blob
cache with Linux, Dawn and the seed. `gmake native-seed` succeeded
without building `_build/lang`, and its image had the seed's digest.
It then built Hello, Home and `sys.compiler.guest.compile_job`. In the
same clone `lang build` died in the trap, so the trap was in place. With the seed
taken out of the cache the build stopped and named the missing digest.

All 366 programs of `src/` came out alike from the compiler built through C and
from the one built by the seed: 365 binaries with the same bytes and the
same refusal of `sys.garden.main`, which needs a generated file.

## Incompatible changes

Three trials on the mini, each in a clone of its own. Each ended with
Hello running on the changed Bedrock.

| Change | Pinned seed | What it took |
|---|---|---|
| Two op numbers swapped in `cell/sys.h` and an edit of `cell/runtime/mem.c` that gave another runtime digest | Built it | Nothing |
| The RAM and shared words of the binary header swapped | `invalid image header` | An intermediate seed with just the compiler's part, then the whole change, then a seed of its own |
| `while` renamed in the compiler, the C importer and all of `src/` | `E001` in the compiler's source | The same |

A bare `batch.main` in place of the whole image would have failed the first
trial too. With one bit of its runtime digest changed, Bedrock refused `/batch`:
`invalid binary size, ISA, runtime digest, shared word or namespaces`.
