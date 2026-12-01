# 2026-11-30, DHCP and Home first present

Home H8 and the M13 QUIC transport. The checkout opened Home with
`./run.sh`, its normal agent service, a local store and a foreground Metal
window. Times start on the Mac immediately before spawning the script and
end when Dawn returns from presenting the first drawable. The endpoint is
submission to the window surface. Scanout can follow on a later refresh.

We used the [M5 Max Garden VM](README.md#november-2026-mac-setups) with
EL0 cells. The Mac has 16 KiB pages and Linux 7.3.3 has 4 KiB pages.
Each sample starts a new VM, presents once and halts. The store and the
host filesystem cache carry across samples. Other developers were
compiling on the host throughout the session.

## First present

A temporary probe in the runner read the Mac uptime clock in
`SurfaceView.presented`. A second timestamp comes from Linux's
`Run /init as init process` console line and starts at guest boot.
In the matched comparison the same runner selected either the old
`ip=dhcp` command line or deferred acquisition. We warmed each path
once, then alternated their order in pairs.

| Median (range), eight repeat launches per path | Kernel DHCP | Deferred DHCP |
|---|---:|---:|
| Script to first Dawn present | 488 ms (464–548) | 492 ms (474–545) |
| Linux boot to execution of PID 1 | 70.3 ms (61.2–72.6) | 25.8 ms (21.2–29.8) |

The ranges for first present overlap. The 45 ms reduction in guest boot
did not translate into a measurable improvement in median visible startup
with promptly answering DHCP and a shared Mac (one-minute load 45–54).
An earlier matched series on the in-process prototype measured 681 ms
with kernel DHCP and 593 ms deferred. The separate baseline on main
(`6aa7f17f`) measured 486 ms (466–531) over seven repeat launches.

## A delayed address

A temporary runner probe disconnected the virtual NIC at VM start and
reattached NAT five seconds later. With the QUIC role present, Home
reached first present at 444 ms, answered a ping before reconnection,
and obtained a lease after NAT was reattached at 5.64 s. The times
include launching the test window and VM. On the kernel-DHCP control,
Linux reached PID 1 at guest time 5.35 s. Its window reported an asleep
display, so there is no first-present sample for that control.
[Earlier six-second DHCP wait](gui-color-text.md#physical-input-on-an-empty-home)

## First QUIC exchange

`gmake quic-echo QUIC_CASE=echo` with the C provider. The time is the
caller cell's `wall=` at its exit: from its start through one connection
and one echo. The caller sends its first flight about 10 ms after it
starts.

| Address | Caller cell | Linux boot to PID 1 |
|---|---:|---:|
| Deferred DHCP, 16 runs | 16–20 ms | as above |
| Deferred DHCP under load, eight runs | 22–29 ms in three, 1,020–1,026 ms in five | not taken |
| Fixed, set by the task on its wake, six runs | 40–73 ms | 24 ms |
| Fixed, the kernel's static `ip=`, three runs | 17–20 ms | 43–51 ms |

The task waits for the link to report carrier before its first DISCOVER.
In ten runs with a temporary timestamp, carrier came within a millisecond
of bringing the interface up, the lease was held 1 to 3 ms after the
DISCOVER and 59 to 78 ms after boot, and that was before the caller's
first flight every time. The 16 runs of the first row had no timestamp.
A first flight sent before the lease is lost, and QUIC sends it again
after one second. The `loss` case, which drops a flight itself, passed
12 of 12 at 1.0 s.

The lease does not always win that race. The second row is a later
sitting on the same guest, alternated with a fixed-address runner at a
one-minute load average of 10 to 17. The caller took 22, 27 and 29 ms in
three boots and 1,020 to 1,026 ms in five.

Two earlier forms of the task cost that second or more. One sent the
DISCOVER in the instant it brought the interface up. It went unanswered
in 8 of 10 runs, the lease came at 1.1 s after the second DISCOVER, and
the caller took 3.0 s. The `loss` case then reached its five-second
handshake timeout in 14 of 18 runs. The other waited a fixed 10 ms in
place of the carrier check. Its lease came 6 to 15 ms after the DISCOVER
in eight runs taken alongside the carrier runs, and 20 to 455 ms in ten
runs twenty minutes earlier. That was after the first flight, and the
caller took 1,013 to 1,018 ms.

The two fixed rows predate the carrier wait. They were taken on the task
as it then was, so they do not compare with the rows above them. The
follow-up's entry, docs/measurements/fixed-guest-address.md on its
branch, measures a fixed address against this guest. They are temporary
patches: a task that configures 192.168.64.200 with gateway 192.168.64.1
and no DHCP exchange, and that address on the kernel line with the task
idle. The subnet came from an
earlier lease. The shipping runner cannot yet learn it or choose an
address no other instance has. Kernel DHCP on main was not rerun here.
Its address is in place before PID 1, as in the third row.

## Hello

Hello runs the same cell with a memory display and no network role.
On this shared machine the pre-change boot measured 71.732 µs per
synchronous NOP and 79 ns batched. One later run reached the runner's
120-second timeout under compiler load. The shipping image, with an agent
socket to remove that host timeout, measured 49.819 µs synchronous and
40 ns batched and exited zero. These single samples are functional checks
under varying load.
