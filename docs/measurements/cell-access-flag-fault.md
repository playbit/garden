# 2026-12-05, a cell resolves access flag faults, guest hello

The [usual machine](README.md#november-2026-mac-setups): an M5 Max,
Garden Linux 7.3.3 with 4 KiB pages, four vCPUs and 2,048 MiB under
Virtualization.framework, headless, an incognito store, EL0 cells with
nesting disabled. Other sessions shared the Mac, with load averages of 3.7
to 6.2.

The change is in the cell runtime: `resolve_fault` (cell/hcall.c) takes
an access flag fault as it takes a translation or permission fault. It
runs only when a cell's access faults. The control is the runtime of
`main` at `8dda31c9`. Each variant is `tests/hello.c` built by
`tools/build-app.sh` against its runtime. The changed binary is 12 bytes
longer, so the code after `resolve_fault` sits 12 bytes later. Both
variants ran under the same `sv` and init. The builds alternated in one
sitting. Each boot timed one million synchronous NOPs and one million
batched NOPs, 1,000 per doorbell. Both clocks agreed to the printed
millisecond, and every boot ended with exit 0 and no fault record.

| Pair | Control, µs / ns | Access flag, µs / ns |
|---|---:|---:|
| 1 | 23.066 / 28 | 23.100 / 29 |
| 2 | 23.920 / 28 | 24.036 / 28 |
| 3 | 23.528 / 30 | 24.788 / 29 |
| 4 | 22.713 / 27 | 22.944 / 27 |
| 5 | 23.423 / 26 | 24.153 / 29 |
| 6 | 23.176 / 28 | 22.693 / 27 |

Pairs 1 to 3 ran the control first, pairs 4 to 6 the change. Medians
over six boots: control 23.300 µs (22.713–23.920) and 28 ns, access
flag 23.568 µs (22.693–24.788) and 28.5 ns. An earlier sitting of three
boots each, under the G model branch's `sv` at `0711e7b6`, gave control
22.782 µs (22.502–22.954) and 28 ns, access flag 22.532 µs
(22.446–22.849) and 27 ns. The ranges overlap in both sittings, and the
two sittings disagree on the direction of the difference. Hello's NOPs
take no fault, so the change moves no number and sets no budget.
