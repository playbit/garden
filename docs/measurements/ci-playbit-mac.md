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
