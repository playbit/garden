# 2026-12-16, Source commit, checks and application discovery

Milestone 12 study at `b6216d59`. Disposable host prototypes on an
M5 Max, arm64 macOS 27.2, Darwin 27.2.0, 16 KiB pages, trapping UBSan,
no VM. The normal build ran concurrently. Use the work counts to
compare designs. These times set no guest budget.

Import `src` (8,567 definitions, 256 programs, six app records).
Replace `tests.hello.main` with `fn main = { exit 2 }`. No advertised
program changed. Commit from a fresh copy of that draft each time,
rotating ABC, BCA, CAB. Time inside the graph operation includes KV
transactions and excludes process startup, store file I/O and compaction.
All nine commits succeeded.

| Commit | Parses | Binding edges visited | Calls to check | Emitter passes | App folds | Median seconds (range) |
|---|---:|---:|---:|---:|---:|---:|
| A. Whole tree | 2 | 39,084 | 439 | 256 | 6 | 10.34 (10.25–11.56) |
| B. Affected programs | 3 | 78,176 | 2 | 1 | 6 | 1.70 (1.64–1.76) |
| C. Structural commit | 1 | 39,084 | 0 | 0 | 0 | 0.87 (0.79–1.00) |

B read the parent to compare program source hashes, checked the changed
root and folded the advertised programs together. It still refused an
update that broke a personal caller. C verified the tree and its recorded
bindings, skipped semantic checks and wrote no index. It still read the
whole tree. Editing the definition separately took 0.93 s in one run.

**Discovery cost.** On the initial tree, one indexed listing took
0.044 ms with no tree read. Loading the tree and checking six explicit
app records independently took 528 ms in one uncached trial. The sorted
lines matched. The prototype did not cover every indirect declaration
or schema. [Measure browsing and selection separately](../source_plan.md#structural-commits)
before replacing the index.
