# 2026-12-15, direct Channels over a cable between two Macs

[Machines step 7](../machines_plan.md#25-paths) begins with reachability.
Two Garden guests on separate Macs exchanged synthetic data through
[the existing link cell](../../src/sys/link.g). The only network path for
that data was a direct TCP connection between the Macs. Neither guest
had a NIC, an account or an AP. The hosts retained a separate management
connection for SSH setup and console collection. No internet connection
was needed. Isolation applies to the experiment's LAN and guests.

```mermaid
flowchart LR
  subgraph A["Mac 1"]
    P["Ping"] <-->|Channels| L["sys.link"]
    L <-->|Frames| T["Test adapter"]
    T <-->|Peer port 2| X["Host helper"]
  end
  X <-->|TCP on bridge0| Y
  subgraph B["Mac 2"]
    Y["Host helper"] <-->|Peer port 2| U["Test adapter"]
    U <-->|Frames| R["sys.link"]
    R <-->|Channels| Q["Pong"]
  end
```

The [G fixture](../../src/tests/direct_link.g) runs the app and test
adapter in one cell per guest. It spawns the ordinary `sys.link.records`
cell. Far starts its lease before signaling Near. A two-byte length
delimits each frame on the byte stream. The [Mac helper](../../tools/sharing/direct-link.py)
supplies a role and copies bytes between the local peer socket and TCP.
Only the link cells sequence, acknowledge delivery, return credit, retry
and renew leases. Each full record travels as Prefix and Tail with one
credit. There are four credits on the data direction.

**Trusted test cable only.** The two operators select addresses in advance.
The start signals stand in for confirmation. There is no discovery, peer
authentication, encryption, user approval or grant protocol. Never point
this at a real service. This is the first experiment before the
[two strangers test](../spaces.md#acceptance-test-for-two-strangers).

## Choice of path

| Arrangement | What it takes |
| --- | --- |
| Peer port and a host TCP socket | Works today. [Port 2](../kvts.md#5-in-a-cell) already carries a byte stream. One fixture owns the port on each Mac. It cannot concurrently serve another raw peer client. |
| VZ NAT and host UDP forwarding | Both guests could send out to local helpers first. The helpers would have to learn each guest address and port. A full link frame exceeds a datagram. This needs a record transport or reassembly and flow control. |
| Bridged NIC and guest QUIC | [Bridging](https://developer.apple.com/documentation/virtualization/vzbridgednetworkdeviceattachment) requires an entitlement absent from [Garden](../../host/macos/Garden.entitlements). An isolated cable still needs guest addressing and an inbound service. |
| Two outbound guest connections through an AP | Existing measured comparison. Requires a relay and the current adapter derives its secret from a shared account. |

[The runner](../../host/macos/main.swift) selects VZ NAT with
`network=1` and supplies `dhcp=1`. [Init](../../apps/init.c) gives the
UDP Channel to the QUIC role. [Bedrock](../../bedrock/udp.c) binds its
single IPv4 socket to an ephemeral port at first send. Its Channel has
no listen address configuration. It requires unfragmented datagrams and
limits payloads to [1,452 bytes](../../cell/sys.h). The [QUIC service](../quic.md#caller-contract)
initiates connections. Accepting streams on a connection does not accept
new connections. Changing the NIC alone would leave both gaps. These
alternatives were assessed from code, without timing a new QUIC path.

Keep the host byte stream for the next Mac experiment. Keep paired
session state and the decision to offer a Channel in the guest. An
address only gives a candidate route. Review offline verification and
mutual consent before implementing either. Only after both approvals
should an application receive its scoped endpoint. Decline must deliver
nothing. Revisit transport choice for multiplexing, loss and other hosts.
The experiment changes no Bedrock, runner, QUIC or link behavior.

## Reproduce

Build with `gmake`. On each Mac use a fresh private directory. From
the built checkout, stage the following files into each directory with
the same relative paths and symlinks. Do not copy a personal store.
Here is how to stage a local copy before transfer.

```sh
d=$(mktemp -d /private/tmp/direct.XXXXXXXX)
COPYFILE_DISABLE=1 tar -cf - run.sh tools/sharing/direct-link.py \
  _build/Garden.app _build/garden _build/vzrun _build/linux/Image \
  _build/initramfs.cpio _build/apps/init.bin _build/tests/direct_link.g.bin |
  tar -xf - -C "$d"
```

In each staged directory create a disposable sparse store once. Use
`ipconfig getifaddr bridge0` on each Mac to get its link-local address.
Set `here` and `there` to the local and opposite addresses on each.
Check `route -n get "$there"` reports `bridge0` both ways. Set `role` to
`pong` on Mac 2 and `ping` on Mac 1. Start Pong first and wait for
`listening`. Start Ping within 30 seconds.

```sh
test -e _build/store.img || dd if=/dev/zero of=_build/store.img bs=2097152 count=0 seek=524288
python3 tools/sharing/direct-link.py "$role" bridge0 "$here" "$there" 53772
```

The helper binds both local IP and Darwin's `IP_BOUND_IF`, checks the
incoming peer address and enables TCP_NODELAY. Check the printed socket
pairs match, both helpers exit successfully and both consoles report
`direct: ok`. For a same-host control use two separate staged directories
and replace `bridge0 "$here" "$there"` with `lo0 127.0.0.1 127.0.0.1`.

## Results

Garden main `482e8403` plus this fixture. Three fresh boot pairs per
arrangement. Both minis were M4 Pro Mac16,11 (Ping macOS 27.0.1, Pong
27.2). Both routes and both connected socket pairs used bridge0 with
link-local addresses over Thunderbolt, MTU 1,500. The control ran two
VMs on one M5 Max Mac17,7, macOS 27.2. All used 16 KiB host pages,
[Garden Linux 7.3.3](README.md#the-usual-machine), 4 KiB guest pages,
four vCPUs, 2 GiB per VM, EL0, nesting off and disposable stores.
Both minis ran matching guest image and test binary SHA-256 digests.

After the initial offer and reply, Ping timed 100 sequential eight-byte
echoes on its monotonic clock. Percentiles are nearest ranks. Then Pong
checked sequence, length and every payload byte of 512 ordered 4,000-byte
messages. Throughput counts 2,048,000 useful bytes through receipt of
the final count. Neither timer includes boot or connection setup.

| Hosts and path | Mean RTT (µs) | p50 / p95 / p99 (µs) | Bulk (µs) | MiB/s |
| --- | ---: | ---: | ---: | ---: |
| Two minis, cable | 2,089 | 2,079 / 2,305 / 2,402 | 103,396 | 18.890 |
| Two minis, cable | 2,187 | 2,162 / 2,498 / 2,752 | 112,663 | 17.336 |
| Two minis, cable | 2,170 | 2,125 / 2,485 / 2,627 | 103,965 | 18.786 |
| One Mac, loopback | 521 | 525 / 728 / 787 | 96,937 | 20.148 |
| One Mac, loopback | 479 | 454 / 682 / 770 | 98,322 | 19.865 |
| One Mac, loopback | 456 | 400 / 769 / 881 | 106,984 | 18.256 |

The two-host medians were 2.170 ms and 18.786 MiB/s. An earlier pilot
without the pre-link idle interval measured 0.497 ms and 69,172 µs for
bulk on the minis, 0.455 ms and 101,469 µs on loopback. Keep the pilot
separate. The reason for the RTT spread across versions is unknown.
The [earlier AP benchmark](ap-window.md#paired-results) reported 3.852 ms
and 5.509 MiB/s at 512 records on two minis. That route also included
QUIC, encryption, NAT, a UDP forwarder and a different warmup and build.
These figures cannot isolate the cost of relaying.

## Idle work and memory

Measure each end separately. After the guest signals ready but before
starting the link, let it settle for one second and sample eight idle
seconds. Repeat starting one second into a 12-second application pause
after bulk. Ping checks one more echo after the pause. In every linked
sample each end sent and received 168 TCP payload bytes in about eight
seconds, consistent with four 40-byte lease frames plus their lengths
each way. This excludes TCP headers and acknowledgements.

Sum the runner and Python helper's `ps` CPU time and RSS per endpoint.
Report end-of-interval RSS and the within-boot change, median (range)
in KiB over six endpoints. CPU ranges are seconds used per interval,
with only 0.01 s resolution per process.

| Arrangement | RSS before | RSS linked | RSS change | CPU before | CPU linked |
| --- | ---: | ---: | ---: | ---: | ---: |
| Two minis | 54,560 (54,192–56,336) | 54,624 (54,352–56,464) | +88 (48–176) | 0–0.01 | 0.01–0.02 |
| One Mac | 63,792 (62,640–64,864) | 63,848 (62,704–64,944) | +72 (16–96) | 0–0.01 | 0–0.01 |

These process samples exclude separately accounted virtualization work
and kernel socket buffers. The change includes the workload and logging.
It cannot establish guest cell memory, peak RSS or cost per extra link.
