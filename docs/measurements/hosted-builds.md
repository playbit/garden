# 2026-12-29, small test images and concurrent development builds

Local baseline for [hosted development](../machines_plan.md#hosted-garden-for-development).
M5 Max Mac17,7, 18 CPUs, 128 GiB, macOS 27.2, 16 KiB host pages.
Direct Virtualization.framework guests, Garden Linux 7.3.3, 4 KiB
guest pages. Existing artifacts in the #971 planning checkout before
refreshing main. No AWS run.

## What one test needs

The development initramfs list named 554 files totaling 156.91 MiB
before cpio framing. Of those, 509 under `/tests/` accounted for
129.31 MiB. Sum the byte sizes of the input paths on the `file`
lines, including repeated inputs for different guest names.

Keep the directories and device nodes, Bedrock, the cell launcher and
one test. After a build, from the repository root on the Mac:

```sh
d=$(mktemp -d)
mkfile -n 256m "$d/store.img"
for app in hello.bin hello.g.bin; do
    ram=256
    if [ "$app" = hello.g.bin ]; then ram=128; fi
    awk -v test="/tests/$app" '$1=="dir" || $1=="nod" || $2=="/cell" || $2=="/init" || $2==test' \
        _build/initramfs.list > "$d/$app.list"
    _build/linux/gen_init_cpio "$d/$app.list" > "$d/$app.cpio"
    _build/vzrun _build/linux/Image "$d/$app.cpio" "console=hvc0 -- /tests/$app" \
        "$ram" 1 disk="$d/store.img" timeout=15
done
```

| Root | Initramfs | Guest RAM | Store | Cell exit |
|---|---:|---:|---|---:|
| C Hello | 496 KiB | 256 MiB | fresh | 0 |
| G Hello | 544 KiB | 128 MiB | reopened | 0 |

Each ran once with one vCPU, no checkout share and the same 4.7 MiB
kernel. Repeating the recipe at `f8a74d2e4` with a new store gave the
same sizes and exits. Both printed the greeting and completed both
million-operation checks. This tests a directly named guest binary.
It sets no minimum for a staged root, gateway, compiler or desktop.
Configured RAM is distinct from physical residency.

## Multiple worktrees on the same Mac

61 samples about two seconds apart with `ps -Aww -o pid,ppid,pcpu,args`.
Group Clang by generated input path and count concurrent processes.

| Process | Mean | Peak |
|---|---:|---:|
| Top-level gmake invocations | 8.6 | 10 |
| Clang on generated G tests | 12.3 | 16 |
| Clang on other generated G | 5.0 | 10 |
| Virtualization.framework guests | 3.9 | 7 |

A separate inventory grouped generated `.g.o` files by relative path
across built worktrees. For paths seen in multiple trees, 2,582 of
4,138 files repeated an earlier SHA-256 at that path. The inventory
can include stale artifacts. Measure actual cache hits with checked inputs.

One host CPU sample in seconds per case, using `_build/app.env` to
compile each generated C unit and link with the existing native
`APP_OBJS`. For ThinLTO, add `-flto=thin` to that unit, use
`-Wl,--thinlto-jobs=1` and an empty `-Wl,--thinlto-cache-dir=...`
on its first link. Repeat the link unchanged. Sum child user and
system CPU with `getrusage`.

| Generated C | Compile + link | Relink | Thin compile + link | Thin relink |
|---|---:|---:|---:|---:|
| Hello | 0.251 | 0.066 | 0.285 | 0.061 |
| Sketch | 2.171 | 0.062 | 2.490 | 0.070 |

This narrow check leaves common objects unchanged. It cannot predict
whole-runtime LTO performance. First measure skipping duplicate work.
