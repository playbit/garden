# G two-cell request/reply (`tests.ping`), round trip

M5 Max at a load of 84, built by the native compiler: 3,996 ns with 96
channels a cell and 3,915 ns with 152, 16 alternating pairs with overlapping
quartiles.

- [Dec 31, channels that Home holds](../home-channels.md#time)

M4 Pro, eight alternating pairs. 2,976 ns with 68 channels a cell and
2,976.5 ns with 96.

- [Dec 25, channel limit](../channel-limit.md)

M5 Max, 2,766.5 ns with immediate conditional pulls and 2,897 ns before, eight
alternating pairs. Batched C took 2,602 and 2,507.5 ns.

- [Dec 16, conditional receives](../immediate-receive.md)

M4 Pro under other load, built by the native compiler: 16.0 µs, and 16.3 µs
before a change to its channel scan, 12 alternating pairs with overlapping
ranges. Not comparable with the M5 Max figures above.

- [Dec 25, native pulls](../native-pulls.md)

M4 Pro under other load: 3.10 µs built by the native compiler, where a send
shares the doorbell of the receive after it, and 16.4 µs before. The C build
took 3.03 µs. 12 rounds in turn.

- [Dec 27, one doorbell](../native-one-doorbell.md)

M5 Max at a load of 4 to 8: 2,778 ns built by the native compiler, 2,768 ns
before its scheduler gave turns in a busy cell and 2,681 ns through C.
24 rounds in turn, with overlapping quartiles for the two native builds.

- [Dec 29, turns in a busy cell](../native-turns.md)

Idle M4 Pro: 2,898 ns built by the native compiler and 2,911 ns before owned
values were released without recursion, 12 alternating pairs.

- [Jan 1, iterative drops](../iterative-drop.md#time)

M4 Pro, twelve alternating pairs built by the native compiler: 2,968.5 ns
with records in fixed arrays and 2,882.5 ns in tables that grow.

- [Jan 1, record tables](../native-record-tables.md#exchanges)

Idle M4 Pro: 2,898 ns built by the native compiler and 2,911 ns before owned
values were released without recursion, 12 alternating pairs.

- [Jan 1, iterative drops](../iterative-drop.md#time)

M4 Pro at a load of about 5: 2,785 ns with waits, receive demand and
deadlines in lists and a heap, and 2,775 ns before, 20 rounds in turn. No difference beyond the spread.

- [Jan 1, waits at their resources](../native-resource-waits.md)

M4 Pro, sixteen alternating pairs on a busy Mac built by the native compiler:
2,970 ns with a wait for room among the pending sends and 2,980 ns with it in
the handle's slot.

- [Jan 1, waits for room](../room-in-the-handle.md)
