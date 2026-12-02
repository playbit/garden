# 2026-12-02, app-index fixture and CI toolchain cache

The Tests workflow ran on fresh GitHub-hosted arm64 macOS 26.7.2 runners.
It used GNU make 4.4.1 and Homebrew LLVM and lld 23.1.6. Each job checked
formatting and ran `test-host` from a clean checkout. All five jobs passed.

| Run | Image version | Toolchain setup | App-index section | Host tests | Job |
|---|---|---:|---:|---:|---:|
| [Original PR](https://github.com/playbit/garden/actions/runs/46936149801/job/143658262545) | 20261130.0538.1 | 25.7 s | 34.3 s | 117.3 s | 2m45s |
| [Baseline on main](https://github.com/playbit/garden/actions/runs/46941022567/job/143675279788) | 20261123.0526.1 | 56.6 s | 69.2 s | 221.5 s | 5m17s |
| [Cache miss](https://github.com/playbit/garden/actions/runs/46942662132/job/143681415532) | 20261123.0526.1 | 18.4 s | 4.2 s | 97.1 s | 2m22s |
| [Cache miss on the other image](https://github.com/playbit/garden/actions/runs/46943141585/job/143683304805) | 20261130.0538.1 | 42.4 s | 6.5 s | 199.4 s | 5m00s |
| [Cache hit](https://github.com/playbit/garden/actions/runs/46943278552/job/143683863232) | 20261123.0526.1 | 17.9 s | 7.0 s | 201.1 s | 4m28s |

The two baselines used the same Git tree as `dc2b964`. The three changed
runs used `7e5248a`. Step times come from the job logs. Toolchain setup
ends when formatting starts and includes the cache lookup and restore.
The app-index interval starts at the test script's app-index marker and
ends at the documentation-examples marker. It includes the index-limit
tests in both versions. Host tests include the full-tree round trip. Job
time is GitHub's start-to-completion interval, including cache saves.

The fixture commits and branches a two-app tree. The round-trip test
checks the production directory scan against the index of the source
graph it already committed. In the warm run the fixture section finished
62.2 seconds sooner than in the fresh baseline. Other language tests run
concurrently, and the host-test step finished 20.4 seconds sooner.

On the cache hit, Homebrew tool discovery took 4.3 seconds and restoring
398 MiB of installed tools and libraries took 13.6 seconds. Actions skipped
the install step. Warm job time was 49 seconds shorter than the fresh
baseline on the same image version. The spread between the two baselines
shows why one job is a poor estimate of the saving on the next runner.
