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

```sh
gmake -j8 build
tools/build-app.sh tests.hello.main
./run.sh incognito=1 _build/tests/hello.g.bin
```
