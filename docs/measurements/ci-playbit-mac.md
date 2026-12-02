# 2026-12-02, Garden CI steps on pbmini2

Four native runs on the Playbit Mac mini M4 Pro (Mac16,11), macOS 27.2,
Darwin 27.2.0, 16 KiB pages, 14 logical CPUs. Each used a fresh checkout,
`CI=true`, GNU make 4.4.1, Homebrew clang and lld 23.1.5, and the selected
Xcode host compiler. The commands ran over SSH as the CI machine user.
Times exclude checkout and GitHub job scheduling.

| Run | Revision | Build lang | Check format | Host tests | Of host tests, app-index section |
|---|---|---:|---:|---:|---:|
| 1 | dc2b964, original | 9.61 s | 1.57 s | 39.06 s | 18.90 s |
| 2 | 7e5248a, fixture | 9.42 s | 1.41 s | 29.01 s | 0.84 s |
| 3 | 7e5248a, fixture | 9.42 s | 1.41 s | 29.62 s | 0.78 s |
| 4 | dc2b964, original | 9.52 s | 1.43 s | 40.48 s | 19.95 s |

All four runs passed. The commands were `gmake _build/lang`,
`./tools/format.sh --dry-run`, and `gmake -j14 test-host`. The app-index
interval runs from the app-index marker to the documentation-examples
marker in both scripts. Other tests run in parallel. On this shared Mac
the fixture reduced average host-test time from 39.77 s to 29.32 s.
The starting one-minute load averages were 4.17, 10.53, 11.07 and 10.37.

## GitHub Actions

Two manual Tests runs exercised both Garden runner slots on the same physical
Mac. They ran one at a time. The baseline uses the original `dc2b964` tests
with the same workflow as the fixture. Both jobs passed the installed-tool
check and skipped Homebrew installation and cache restoration.

| Actions job | Runner | App-index section | Host tests | Whole job |
|---|---|---:|---:|---:|
| [Original tests](https://github.com/playbit/garden/actions/runs/46950100740/job/143708628643) | pbmini2-garden-2 | 19.83 s | 40.55 s | 61 s |
| [Two-app fixture](https://github.com/playbit/garden/actions/runs/46949445383/job/143706392266) | pbmini2-garden-1 | 0.85 s | 29.79 s | 51 s |

The app-index section finished 18.98 seconds sooner. The host-test step
finished 10.76 seconds sooner (27%) with the full-tree check enabled.
Both jobs spent another 11 seconds building the host compiler and checking
formatting. Host-test and app-index times come from log timestamps. Whole-job
times use GitHub's job start and completion timestamps and exclude queue time.
