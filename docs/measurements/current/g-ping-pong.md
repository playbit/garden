# G same-cell rendezvous (`tests.ping_pong`), round trip

M4 Pro, eight alternating pairs. 20.46 ns with 68 channels a cell and
20.19 ns with 96.

- [Dec 25, channel limit](../channel-limit.md)

M5 Max, 20.17 ns with explicit demand and 20.66 ns before, eight alternating pairs.

- [Dec 15, Mailbox](../mailbox-demand.md)

M4 Pro under other load, built by the native compiler: 53.8 ns with a scan
up to the highest channel used and 92.5 ns with one of the whole table,
16 alternating pairs. Not comparable with the M5 Max figures above.

- [Dec 25, native pulls](../native-pulls.md)

M4 Pro under other load: 53.5 ns built by the native compiler, 52.5 ns before
a change to messages between cells and 23.8 ns through C. 12 rounds in turn,
with overlapping ranges for the two native builds.

- [Dec 27, one doorbell](../native-one-doorbell.md)

M4 Pro at a load of 5 to 8: 55 ns built by the native compiler, 54 ns before
its scheduler gave turns in a busy cell and 28 ns through C. Beside a task
that sleeps, 107, 61 and 28 ns. 12 rounds in turn.

- [Dec 28, turns in a busy cell](../native-turns.md)
