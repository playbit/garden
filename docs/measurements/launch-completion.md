# 2026-12-18, watched START, storage and stalled receiver capacity

[Usual M5 Max Garden VM](README.md#the-usual-machine), Mac17,7,
macOS 27.2 (Darwin 27.2.0), 16 KiB host pages, Linux 7.3.3 with
4 KiB pages, four vCPUs, 2,048 MiB, EL0 without nesting. A fresh
256 MiB disk per comparison. Two completed runs agreed on every count.
An initial fixture boot blocked before the trials because it omitted
the first boot receive credit.

A temporary test init made a depth-16 reply Channel. Withhold all
receive credits and send 32 distinct 32-byte results with
`SYS_MSG_NOW`, then a two-byte ordinary reply. For the pair reserve
the first 16 on one writer and the rest on the other. For the batch,
call init's result hook 32 times, send the ordinary reply, then pull
the notice, reply and batch. Check every accepted target, code and
readiness flag. The [permanent test](../../tests/start/completion.c)
uses 32 real children for the batch case.

| Transport | Extra readers | Extra Channel bytes | Results kept | Reply accepted |
|---|---:|---:|---:|---|
| Shared reply FIFO, individual sends | 0 | 0 | 16 | No |
| Private depth one | 32 | 2,244,224 | 32 | Yes |
| Two dedicated depth 16 | 2 | 140,264 | 32 | Yes |
| Notice and batch on reply FIFO | 0 | 0 | 32 | Yes |

Measure the change in `sys_inspect_cell.held` after creating the
extra one-way Channels with both ends in the same share. Each costs
70,132 bytes at either depth. Bedrock reserves the full queue for
each usable direction. This measures Channel charge, excluding any
additional cross-cell grant or G reader state.

- Private delivery needs one creation and writer transfer per watched
  launch. Dropping the reader rejects a late send. The gateway must
  multiplex up to 32 readers and retire each through every failure path.
- A pair needs two grants and readers, a destination per launch and two
  counts covering both running and buffered results. Forgetting a live
  wait restores capacity. A queued result occupies capacity until read.
- A batch needs a 1,024-byte table, one notice bit and at most 1,024
  bytes of scratch for a drain. One internal round trip per batch
  replaces Channel setup, reader selection and per-queue credits.
  The producer never retries. Pending waits can be forgotten immediately.
  Ready rows stay reserved until the drain. A full table refuses a watch
  before replacement and leaves ordinary requests available.

The comparison measures capacity and storage. It does not measure latency.

## Hello control

One incognito guest boot on main at `6798b5232` and one after the guest change,
one million operations each. Synchronous NOPs measured 5,062 and 2,867
ns per round trip, batched NOPs 8 and 14 ns per operation. After the client review fixes, another boot measured
1,703 ns and 9 ns respectively. Other builds were active. These are smoke runs with no estimate of spread or speed
change. The transport changes no ring, scheduling or mapping mechanism.
