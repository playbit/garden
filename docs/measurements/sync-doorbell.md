# 2026-12-06, a doorbell answered on the cell's CPU, ns per round trip

A cell's doorbell, its page fault and its fault-slot call are one system
call that the launcher's seccomp filter hands to `sv`'s listener, in place
of a write to a pipe, a read of the reply, and `sv`'s SIGSTOP, wait4 and
SIGCONT around the drain. The listener is in synchronous mode
(`SECCOMP_USER_NOTIF_FD_SYNC_WAKE_UP`): the call wakes the cell's `sv`
thread on the cell's CPU and the answer wakes the cell on the thread's, so
a cell and its thread take turns on one CPU and a hand-off brings the
borrowed cell to the lender's CPU. docs/project.md decision 4, docs/m3.md 2,
sv/task.c.

[Garden VM on the M5 Max](README.md#november-2026-mac-setups), 4:50 to 4:52 PM
PT, load average 3.4 to 6.1, no other Garden VM running, `incognito=1`.
Before: `main` at b061530 with the kernel of `linux/package` (Image sha256
76bad647…89ee). After: this change at 819ca05 with the kernel that
`linux/build.sh` built from it (package sha256 b0d483fd…fbc3, Image
bb03cd07…b879). Two worktrees, booted turn and turn about; every run
completed. ns.

| Measure | Before | After |
|---|---|---|
| `tests/hello`, sync, per round trip | 24,347 / 32,644 / 33,745 | 1,115 / 1,202 / 1,149 |
| `tests/hello`, batched, per op | 29 / 38 / 30 | 5 / 6 / 5 |
| `tests/handoff`, an exit (a NOP), three passes, two boots | 30,021, 25,244, 24,459; 24,102, 24,002, 23,520 | 1,142, 1,156, 1,108; 1,132, 1,126, 1,155 |
| `tests/handoff`, a round trip, `MSG_SEND` and `WAIT` in two doorbells a side | 89,078, 93,763, 89,970; 88,216, 86,376, 85,723 | 19,418, 19,882, 18,798; 20,016, 19,054, 18,869 |
| `tests/handoff`, a round trip, both in one doorbell a side | 49,407, 51,537, 50,544; 48,529, 49,258, 49,208 | 2,498, 2,579, 2,394; 2,498, 2,517, 2,485 |
| `tests/handoff`, `sv`'s line, both builds | 3007 taken, 2 recalled for an event, 1 ended by the lender's stop, 2 by the borrowed cell's | the same |
| `tests/ping` with `tests/pong`, standing / batched / counted, two boots | 93,676 / 51,038 / 85,710; 85,685 / 49,173 / 88,039 | 19,402 / 2,407 / 19,219; 19,935 / 2,495 / 19,914 |
| `tests.ping` (G), per round trip | 96,518; 89,265 | 19,406; 19,663 |

What to take from it. A doorbell is a switch on one CPU: hello's exit is
1.1 to 1.2 µs where it was 24 to 34, and a round trip with one doorbell
a side, the hand-off's case, is 2.4 to 2.6 µs where it was 48.5 to 51.5,
about 20 times less. Before, each of those paid the wake of a thread
asleep on another CPU, which costs an idle vCPU's exit through the host.
A round trip that wakes the peer's own thread, two doorbells a side or
G's `tests.ping` whose send is its own doorbell, still pays that wake
once a side: 18.8 to 20.0 µs where it was 85 to 97, which is what the G
runtime's one doorbell per park is to take next. Two of the before
column's three hello boots, 32.6 and 33.7 µs, are above its records (22 to
25 µs, the README's series): against those, the exit is about 20 times
less, not 28.

## What the mechanism costs, in isolation

A standalone program run as `/init` of the Garden VM, kept out of the
tree (tripbench, an experiment that cannot be rerun from here), replays the protocol between two processes and times a
trip, 20,000 after 2,000 untimed, three passes in each of three boots,
4:20 PM PT, load 12 to 14 with another Garden VM running, the kernel of
`linux/package` (it already has `CONFIG_SECCOMP_FILTER`). ns per trip:

| Protocol | Free placement | Both on one CPU | Pinned on two CPUs |
|---|---|---|---|
| the pipe doorbell with SIGSTOP, wait4 and SIGCONT | 35,210 to 46,480 | 2,079 to 2,275 | 34,830 to 47,559 |
| a pipe each way, no signals | 16,297 to 23,552 | 853 to 1,002 | 16,280 to 22,732 |
| seccomp notification, sync mode, ppoll then RECV and SEND (what `sv` does) | 983 to 1,090 | 916 to 1,074 | 16,344 to 22,650 |
| the same, a blocking RECV | 805 to 897 | 767 to 860 | 15,902 to 23,827 |
| seccomp notification without the sync flag | 19,893 to 21,421 | 873 to 1,135 | 16,580 to 21,808 |

With the flag, free placement costs what one CPU costs; without it, a
notification is a cross-CPU wake like a pipe. On a 4-vCPU x86 VM (Linux
6.18) the same exchange with a child that computes about 8 µs between
calls kept its 7.6 to 7.9 µs a trip with two or four such pairs at once,
one 11.5 µs: Linux's balancing still gives busy pairs a CPU each.

## Two busy cells

docs/m3.md 7's acceptance run, `tests/hello` alone and twice on one line,
`incognito=1`, four vCPUs, 5:12 to 5:15 PM PT, load 5.9 to 9.4, no other
Garden VM, alternating; the after column at 51502c7 (with `SV_FDS_CELL`
3), the same kernel. Every run completed. A cell's wall in ms, then its
sync round trip and batched op in ns; host time is the whole `run.sh`,
boot included:

| Run | Before | After |
|---|---|---|
| alone | 29,045 (29,005 / 38); host 29.6 s | 1,306 (1,298 / 7); host 2.05 s |
| two cells, first boot | 61,972 (61,896 / 73) and 62,006 (61,947 / 56); host 62.7 s | 1,640 (1,632 / 7) and 1,628 (1,616 / 9); host 2.33 s |
| two cells, second boot | 43,215 (43,174 / 38) and 43,206 (43,160 / 42); host 43.9 s | 1,232 (1,222 / 8) and 1,241 (1,235 / 5); host 1.70 s |

The synchronous wake does not tie two busy cells to one CPU: each of the
two takes 0.94 to 1.26 times the one-cell wall, and the pair's whole run
takes 1.70 and 2.33 s of the host's time where two runs one after the
other take 4.1 (2 × 2.05, two boots; with one boot, about 3.4).
`main`'s pair took 1.5 to 2.1 times its one-cell wall in this sitting.
