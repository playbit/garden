# 2026-12-29, an instance on another Mac, round trips, bytes and time

A warm `garden run -w 10` of a small program on another Mac took a median
of 770 ms with a connection of its own and 554 ms over a shared one. The
same command on the host itself took 498 ms. A fresh connection costs
about ten network round trips, a shared one three or four.

## Agent stream

Bytes through the `connect` request, counted between the client and `ssh`.

| Operation | Sent | Received |
|---|---:|---:|
| PING, as `garden ping` with its probe | 32 | 44 |
| `garden cells` | 24 | 1,108 |
| `garden run -w 10`, cold and warm | 1,656 | 140 |

A run sends the bytes of [one local START](run-at-source.md). Every reply
begins with the 12-byte WAITING that says the socket is open. The replies
of `cells` grow with the cells. `ssh -v` reported 4,380 bytes sent and 3,340
received for the warm run's whole session, and 2,768 and 4,280 for `cells`.

## Elapsed milliseconds

Medians and ranges of the CLI process, launch to return.

| Where | Samples | Warm run | `cells` |
|---|---:|---:|---:|
| On the host | 5, 7 | 498 (472–513) | 9 (6–12) |
| Fresh connection | 7 | 770 (727–865) | 357 (346–1,489) |
| Fresh connection, second session | 7 | 802 (767–2,592) | 389 (345–1,435) |
| Shared connection | 7 | 554 (525–581) | 142 (122–188) |

Three samples each, with a delay added to every round trip:

| Added delay | Fresh, run | Fresh, `cells` | Shared, run | Shared, `cells` |
|---|---:|---:|---:|---:|
| 0 ms | 868 (739–3,661) | 772 (376–3,358) | 589 (544–639) | 124 (124–125) |
| 100 ms | 1,743 (1,737–1,765) | 1,454 (1,434–1,510) | 890 (879–1,210) | 597 (572–600) |
| 200 ms | 2,710 (2,626–2,713) | 2,464 (2,446–3,596) | 1,192 (1,189–1,291) | 987 (976–989) |

From 100 to 200 ms the medians grew by 9.7 and 10.1 delays on a fresh
connection and by 3.0 and 3.9 on a shared one. The round trips are
inferred from that growth.

Single samples: the first run of Hello after a boot, compilation included,
took 3,666 ms. Remote boots took 773 to 836 ms and an orderly halt 1,005 ms.

## Method

Client: Apple M5 Max (Mac17,7), macOS 27.2, OpenSSH 10.5p1. Host: Apple M4
Pro (Mac16,11), macOS 27.0.1, OpenSSH 10.3p1. Both used the image and tree
of 402b540be with the CLI of this change, 2 GiB guests, EL0 cells and
nesting disabled. Ping between them was 8.1 to 13.6 ms, 10.4 on average.

Both Macs were shared with other builds and VMs, at load averages of 105 to
142. The long upper ends come with that load, and `ssh <host> true` alone
ranged from 250 to 2,134 ms. The ratios carry over better than the times.

The instance is the one that `tests/remote-instances.py` prepares: a staged
root with the gateway and Source, no graphics. The warm run is that test's
`remote.visit.main`, which writes one persistent integer and exits. Runs were
sequential. The shared connection used `ControlMaster auto`. A `ProxyCommand`
held bytes back for half the added delay each way.
