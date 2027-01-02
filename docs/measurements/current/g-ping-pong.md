# G same-cell rendezvous (`tests.ping_pong`), round trip

M5 Max at a load of 84: 66.9 ns built by the native compiler with 96 channels
a cell and 67.5 ns with 152, 40 alternating pairs. Through C 25.6 ns with 96
and 25.4 ns with 144, 32 pairs at a load of 75. Medians.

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

M4 Pro, twelve alternating pairs built by the native compiler: 54.5 ns with
records in fixed arrays and 56.5 ns in tables that grow.

- [Jan 1, record tables](../native-record-tables.md#exchanges)

Idle M4 Pro: 50.8 ns built by the native compiler and 50.7 ns before owned
values were released without recursion, 12 alternating pairs.

- [Jan 1, iterative drops](../iterative-drop.md#time)

M4 Pro at a load of about 5: 61.8 ns with waits, receive demand and deadlines
in lists and a heap, and 55.0 ns before, 20 rounds in turn. Beside 80 parked
receives it reads 63 lines of memory where it read 1,364.

- [Jan 1, waits at their resources](../native-resource-waits.md)

M4 Pro at a load of 4 to 7, twelve alternating pairs: 71.6 ns without limits on
tasks and Channels and 61.3 ns on main before. It stays at 66 to 67 ns in a
program with 1,000 waiting tasks or 10,000 idle Channels beside it.

- [Jan 1, no limits on tasks and Channels](../native-capacity.md)
