# 2026-11-19, two EL0 process cells under the userspace supervisor

On the nested Mac, the largest difference was visible from a cell doing
nothing but reading its counter. While its neighbor revoked a populated
1 GiB mapping, the longest gap between reads was 23.61 ms at the median
with KVM and 27.4 µs with process cells. Two-cell request/reply took
about 62–64 µs in both.

## Ten pairs of boots

Apple M5 Max (Mac17,7), macOS 27.2, Garden Linux 7.3.3, 4 KiB guest Linux
pages, four CPUs and 10,240 MiB under Virtualization.framework. Both
images were built on [PR 248 at fb35bc41](https://github.com/rsms/garden/commit/fb35bc41c83c27a18496d893f9628e2f6b50e51a).
KVM cells ran at guest EL1 under nested virtualization. Process cells
ran at EL0 in that same Linux VM. Both had the same userspace supervisor
channel, hand-off and store code, the same compiled workload object, the
same kernel options and a freshly formatted 16 GiB sparse disk per timed
boot. The pair order alternated. The table gives the median across boots
and the range in parentheses.

| Measurement | KVM | EL0 process |
|---|---:|---:|
| Request/reply, µs per round trip | 61.97 (61.52–65.73) | 63.50 (60.41–68.85) |
| First write after commit, µs per 2 MiB block | 208.6 (203.5–218.9) | 151.0 (136.0–174.3) |
| Revoke a 128 MiB mapping, ms | 3.16 (3.00–3.34) | 0.762 (0.729–0.987) |
| Neighbor's longest gap during that revocation, µs | 45.8 (0.083–96.1) | 0.79 (0.083–20.7) |
| Neighbor's longest gap in its 128 MiB control, µs | 50.9 (0.083–59.7) | 0.083 (0.083–53.3) |
| Revoke a 1 GiB mapping, ms | 55.14 (53.68–59.58) | 5.67 (5.49–6.42) |
| Neighbor's longest gap during that revocation, ms | 23.61 (21.11–28.37) | 0.0274 (0.0199–0.1128) |
| Neighbor's longest gap in its 1 GiB control, ms | 0.0715 (0.0603–0.1303) | 0.0287 (0.0239–0.0521) |

- **Request/reply.** After a warm-up exchange the two cells sent and
  echoed 1,000 eight-byte sequence numbers. Each checked every reply.
  Send and WAIT shared one doorbell per side. The monitor mappings were
  installed afterward so both backends could take the normal hand-off.
- **First write.** The cell filled all 64 MiB of its default store and
  committed with SYNC. It timed one store to the first word of each of
  the 32 blocks. It checked the new words and committed again. After
  *every* timed boot, the ordinary KVM supervisor reopened the same
  disk in a fresh VM and the cell checked every word of the 64 MiB,
  including those untouched since the first commit. All twenty passed.
  The reported interval excludes disk flushes and cold readback.
- **Unmap.** The cell stored a word on every 4 KiB page, read all the
  words back, then dropped the capability that owned the mapping. A
  second, unmapped read capability kept the backing alive until after
  timing. The peer was already sampling its counter on another
  schedulable cell. Atomic flags bracketed the operation. The peer
  counted the interval across the end marker so a stall that covered
  the return was visible. In the control the caller spun for the
  interval the peer had observed. KVM's 1 GiB gaps appeared in every
  boot. The 128 MiB readings overlapped their controls. The 1 GiB EL0
  median was close to its control. The result describes this mapping
  size, access pattern and nested host.

A separate final check of the reproducer also passed both cold reads.
The 1 GiB neighbor gap was 34.53 ms with KVM and 0.387 ms with EL0
(controls 0.145 and 0.323 ms). First write was 264 µs with KVM and
277 µs with EL0 in that pair. The first-write advantage in the ten-pair
series did not repeat in this check.

## What process mode took

The process supervisor can execute just two trusted benchmark roles.
Each is an ordinary Linux process with private code and globals and a
stack, submission ring and completion queue shared with sv. A doorbell
writes one pipe and waits on another. A real Linux write fault delivers
SIGSEGV and the worker sends its address and access type to sv. The same
space code decides whether to take a shadow and grant the write. A worker
applies mapping changes in its own address space and acknowledges them
before sv resumes it. It uses sparse ramfs files as shared backing. KVM
uses its normal anonymous memory with transparent huge pages. These are
end-to-end backend timings and include those backing and transport choices.

An early run committed 31 of 32 changed pages on EL0. The missing page
was in block zero. A child had populated a file page whose address sv had
never touched, so sv's own pagemap missed it. Cold readback reproduced
the loss. The prototype uses mincore on the shared file mapping and
clears resident small pages when recycling a pool unit. This also
accounts for a second difference in Linux behavior. MADV_DONTNEED on
file-backed pages leaves the file contents intact.

The process backend removed the long neighboring stall at 1 GiB while
retaining sv in userspace. A production backend would still need a
capability-only execution environment for arbitrary native code, an
EL0-compatible persistent heap layout and a way to change mappings or
pause a peer that is running. The prototype supports mapping changes at
a worker's rendezvous with sv and rejects concurrent commands and kicks.
Its results give no timings for PR 248's pause operation, a native Pi,
16 GiB mappings, or an in-kernel supervisor.

## Ordinary KVM build

Two alternating before/after pairs of `tests/hello` ran on the same Mac
with 2,048 MiB, four CPUs and disposable disk clones. The baseline used
PR 248's original supervisor pool allocation and doorbell source. The
normal cell binary was byte-identical. The synchronous round trips were
29.455 and 29.390 µs before, 29.462 and 29.267 µs after. Batched ops
were 32 and 33 ns before and 31 ns in both runs after.

## Reproduce

From the repository root on the Mac, build and run the fixed workloads.
The runner uses a new temporary disk for each timed boot, checks the
console for both successful cell exits, then boots the KVM verifier.

```sh
gmake -j8 el0-bench
tools/el0/run.py 10
```
