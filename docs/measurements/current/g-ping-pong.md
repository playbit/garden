# G same-cell rendezvous (`tests.ping_pong`), round trip

M5 Max at a load of 75: 59.8 ns built by the native compiler with 96 channels
a cell and 60.3 ns with 144, 40 alternating pairs. Through C 25.6 and 25.4 ns,
32 pairs. Medians. The pairs' own differences have a median of 0.2 and 0.0 ns.

- [Dec 31, channels that Home holds](../home-channels.md#time)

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

M5 Max at a load of 4 to 8: 46.9 ns built by the native compiler, 47.2 ns
before its scheduler gave turns in a busy cell and 21.1 ns through C, 24 rounds
in turn. The same exchange in a longer program, beside a task that sleeps:
96, 52 and 22 ns.

- [Dec 29, turns in a busy cell](../native-turns.md)
