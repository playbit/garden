# Hover and press, 1,000 grouped boxes on the M5 Max Garden VM

In the dense payload comparison, 1,000 grouped boxes occupied 3,047
resident pages of 4 KiB with implicit zero initialization, 2,779 with
either direct or dense slots. All three preserved both state fields.

Five boots per layout in the [compatibility study](../scene-compatibility.md#storage-independent-of-the-wire)
found 539 fewer resident guest pages with implicit zero initialization
alone. Splitting ink and crop arrays saved 448 KiB of declared storage
and 12 additional pages. The wire and 80 MiB test grant stayed fixed.

The experimental ink record halves 2,000 updates from 128,000 to
64,000 bytes. Median write and apply times were 34.5 and 156.8 µs,
versus 38.4 and 172.1 µs today. Snapshot composition took 70.6 versus
73.1 µs. Timing ranges overlap. The same 80 MiB grant backed 448 fewer
resident pages of 4 KiB each.

- [Dec 19, retained payloads by live count](../scene-dense.md)
- [Dec 18, retained payloads and both frames](../scene-payload.md)
- [Dec 18, optional ink](../scene-ink.md)
- [Dec 7, initial states](../ui-states.md)
