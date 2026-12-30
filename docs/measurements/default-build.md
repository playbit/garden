# 2026-12-29, Garden without its tests by default, build time and processor time

`gmake` built every test program and ran the host tests. It now builds
Garden, and `gmake full` does all of it.

| From an empty `_build`, downloads in place | Elapsed | User and system |
|---|---:|---:|
| `gmake build`: 35 G programs, 257 C compilations, 148 links | 637 s | 433 s |
| then `gmake test-programs`: 403 G programs | 1,086 s | 1,700 s |
| then `gmake test-host` | 414 s | 868 s |

The three together are what `gmake` did before: 3,001 s of processor time,
seven times the first row.

| With all of that built | Elapsed | User and system |
|---|---:|---:|
| `gmake build`, nothing changed | 0.37 s | 0.26 s |
| `gmake`, nothing changed | 8.2 s | 3.6 s |
| `gmake` after an edit of one test program | 34 s | 21.8 s |
| `tools/build-app.sh` for that test | 1.7 s | 0.8 s |

`gmake` also formats every C file, which is the difference between the
first two rows. After any edit under `src/` it runs `lang` for each of the
35 programs, and compiles only those whose C changed.

[M5 Max](README.md#november-2026-mac-setups), `-j6`, one run of each.
Load average was 140 to 180 from other work, so elapsed times are upper
bounds. Compare processor time.

```sh
gmake -j6 build
gmake -j6 build test-programs
gmake -j6 test-host
```
