# 2026-12-01, first QUIC exchange when the provider waits for a route

Home H8 and the M13 QUIC transport. A QUIC provider asks the UDP device
for its route and writes no packet until the answer, which comes when the
DHCP task holds a lease. Before, its first flight met no route.

We used the [M5 Max Garden VM](README.md#november-2026-mac-setups) with
EL0 cells. The Mac has 16 KiB pages and Linux 7.3.3 has 4 KiB pages. Other
sessions were building and booting VMs on the host. Its one-minute load
average was 3 to 9.

## Where the second went

Temporary timestamps in the DHCP task and the UDP send, on main, with no
other NAT VM running. Times are since guest boot. The OFFER was stamped in
four of the boots and the lease in fourteen, so the two ranges are of
different boots.

| Event | Boots | Time |
|---|---:|---:|
| The task is woken and sends its DISCOVER | 14 | 49 to 57 ms |
| The provider's first datagram, lost with no route | 14 | 54 to 64 ms |
| The server's OFFER arrives | 4 | 244 to 317 ms |
| The lease is in place | 14 | 211 to 455 ms |
| The provider sends that datagram again | 14 | about 1,060 ms |

REQUEST to ACK took 1.2 to 1.4 ms. A trial that asked for the previous
address directly, without a DISCOVER, was acknowledged 237 to 264 ms after
boot in eight of eight boots. So in that sitting the server's first answer
of any kind took that long. How long it takes varied between sittings, as
below, and with a second NAT VM already running it comes within
milliseconds.

## Before and after

`quic-peer -case echo` with the C provider. The time is the caller cell's
`wall=` at its exit, which `sv` counts from its own start: init, both
cells' starts, one connection and one echo. That origin is about 50 ms
after the guest boot the first table counts from. Each sitting alternated
main's supervisor and provider with this change's in pairs, on one kernel
and one runner, after one warm-up pair.

| Sitting | Main | The provider waits |
|---|---:|---:|
| No NAT VM of ours beside it, ten boots each | 1,015 to 1,019 ms | 42 to 60 ms |
| The same after a 75-second pause, six boots each | 1,014 to 1,020 ms | 47 to 52 ms in five, 823 ms in one |
| A NAT VM of ours held running beside it, eight boots each | 13 to 22 ms | 13 to 15 ms |

The wait now ends at the lease. The lease was not stamped in these
sittings. With about 13 ms for the exchange itself, as the third row
has, it came some 30 to 45 ms after `sv` started in the first two rows,
and at about 810 ms in the one slow boot. That is much sooner than in
the sitting of the first table, an hour earlier, with the same label.
Other sessions boot VMs on this Mac and we did not look for theirs, so
"no NAT VM beside it" is of ours only. An earlier form of this change, which held requests instead of
packets, took 179 to 242 ms in ten boots of the sitting whose leases are
in the first table, against 1,011 to 1,013 ms on main.

With `dhcp=1` and no NIC, a connection ends at its five-second handshake
timeout on both providers, the caller is told, and every cell exits, as
on main.

## Hello

Hello on main's supervisor and on this one, alternated, two boots each:
25.43 and 25.99 µs per synchronous NOP and 30 and 35 ns batched before,
25.40 and 24.83 µs and 29 and 29 ns after. The change adds no system call
to a delivery: the lease is polled when a provider asks and when the
task's FIFO becomes readable.
