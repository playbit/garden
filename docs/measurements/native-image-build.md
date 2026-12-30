# 2026-12-29, Garden's own programs through native G, build time and processor time

The default build makes 35 G programs. They came from generated C and
Clang, and now come from the [native compiler](../running.md#g-programs)
in one VM. A clean build takes 28.1 s, and took 50.9 s.

| | Through C | Native |
|---|---:|---:|
| `gmake -j8 build` from an empty `_build` | 50.9 s | 28.1 s |
| its user and system time on the host | 261.3 s | 52.3 s |
| `gmake build`, nothing changed | 0.17 s | 0.16 s |
| `gmake`, nothing changed, which formats | 2.4 s | 2.2 s |
| `tools/build-app.sh tests.hello.main`, first | 0.63 s | 0.93 s |
| the same after an edit of the test, two runs | 0.53, 0.47 s | 0.93, 1.03 s |
| `gmake build` after that edit, two runs | 12.7, 12.0 s | 6.8, 6.6 s |
| Boot of `hello.g.bin` | 1.66 s | 1.56 s |
| `initramfs.cpio` | 3,146,752 bytes | 3,149,824 bytes |

Processor time on the host leaves out what the VM uses, so the second row
is no comparison of the compilers. One small test takes 0.4 to 0.5 s
longer to build than through C, because a VM starts for it.

`gmake -j8 full` through C, which was the default build, took 276.3 s and
2,232 s of processor time from an empty `_build`.

M5 Max, macOS 27.2, downloads in place. Clean rows are one run each,
C first. Load average was 8 to 22 over the last minute from other work.
Through C is 31927d007, native is 9f0a14342.

## Memory of the build

| Programs in one VM | Time | Peak resident memory of the VM's process |
|---|---:|---:|
| The 35 of the default build | 5.9, 5.4 s | 1,067, 1,050 MiB |
| Home alone | 3.1, 3.2 s | 231, 231 MiB |

Two runs each, `ps` read every 50 ms, all programs compiled anew at
959d0d982 with 69fed8d6b merged. Other VMs came and went at a load of 8 to
9. The rows are the process that both runs had in common.

## What it costs at run time

The image and Garden.app now carry the native `sys.fs`. It opens a project
with 500 saves in 250 ms, and the one built through C in 147 ms. Reading
the saves copies many records with slices, and the native runtime does that
by a table of each type's layout. [Where the time goes](native-slice-copies.md)

| `tests/record-lookup.py`'s project of 500 saves | Median | Range |
|---|---:|---:|
| Service through C | 146.7 ms | 145.4–147.4 |
| Native service | 249.7 ms | 247.0–251.9 |

Twelve boots of each, turn and turn about, on the same kernel, client and
Bedrock, those of 32607ff62 with 69fed8d6b merged. The service through C is
`_build/apps/fs.g.bin` of 31927d007, copied beside the native one and named
in its place on the command line of the test's `project`. Each service opened
the disk it had made. Load average 5. Home's first frame [does not differ](native-default.md).

## Run it

```sh
gmake -j8 build
tools/build-app.sh tests.hello.main
./run.sh incognito=1 _build/tests/hello.g.bin
```
