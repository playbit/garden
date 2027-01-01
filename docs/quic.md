# QUIC connections and streams

Milestone 13 uses a transport cell to connect a Garden application to an
IPv4 peer using QUIC v1. The local application chooses the peer address,
expected DNS name, ALPN and trust anchor. Callers can supply a DER
certificate. The native G provider also accepts an ML-DSA-65 pin in the
CONNECT request. The profile tool reads a PEM or DER public key and sends
`GRDNPIN1` followed by the 64-byte SHA-512 digest of its DER
SubjectPublicKeyInfo. The echo test uses the public certificate of its
per-run CA and its own ALPN. The AP client supplies its configured values. The QUIC cell keeps TLS secrets and packet buffers in volatile
cell memory. Linux supplies UDP, kernel randomness and a monotonic clock.
Linux kTLS handles TLS records on an established TCP connection after the
handshake. QUIC carries TLS handshake messages in CRYPTO frames over UDP
and applies its own packet and header protection. The provider therefore
uses the TLS handshake secrets directly. [Linux kTLS](https://docs.kernel.org/networking/tls.html) ·
[TLS for QUIC, sections 4 and 5](https://www.rfc-editor.org/rfc/rfc9001.html#section-4)

```mermaid
sequenceDiagram
    participant I as Init
    participant A as Client cell
    participant Q as QUIC cell
    participant S as Bedrock
    participant P as Host peer
    S->>I: UDP Channel
    I->>Q: UDP Channel and service endpoint
    I->>A: Service endpoint
    A->>Q: CONNECT with identity, trust and reply capability
    Q->>S: Datagram
    Q->>Q: Wait for input or the loss deadline
    S->>P: UDP over virtio-net
    P->>Q: Handshake packets via the UDP Channel
    Q->>A: Authenticated connection endpoints
    A->>Q: OPEN
    Q->>A: Stream endpoints
    A->>Q: WRITE then FIN
    P->>Q: Echo and peer FIN
    A->>Q: READ
    Q->>A: Ordered bytes, then EOF
```

## Boot and authority

A test boot names the provider with `quic=` and one caller with
`quic_client=`. Both values are binary indices on the boot line. The
Mac runner attaches a NAT virtio NIC and puts `dhcp=1` on the line. With
that word, a Linux DHCP task for `eth0` sleeps until the boot line or a
stored root requests QUIC. Init immediately receives
the UDP Channel. The lease comes later, after tens or hundreds of
milliseconds, or within milliseconds when another VM already has the Mac's
NAT network up. Otherwise the Mac builds that network and starts its DHCP
server only after the VM has asked, with the guest already running. On a
loaded Mac that took 9 seconds. The DHCP task's DISCOVERs go out at
0, 1, 3, 7 and 15 seconds, so its lease then came at about 15.

So a provider asks the UDP device for its route when it starts, and
writes no packet until the device answers. It takes connection requests
meanwhile. For 30 seconds from its start no connection or name lookup ends
for want of a route, and the route starts each one's five seconds. With no
route after that, a dial by address has five seconds from its request. A
name lookup has five from when it starts, shared by the dials that wait on
that name. The device
answers at once when no lease is awaited or one is held, and
otherwise when the task's lease arrives. A datagram sent with no route is
still lost, as on the wire, and the transport retransmits it: that is what
a lease lost later costs. Timers continue to run.

The task owns the NIC across Bedrock restarts. Time spent paused counts
toward finite leases. If the VM resumes after expiry, it reacquires the
address. Routine clock corrections preserve the remaining lease.
Before executing a different stored Bedrock, the loader wakes the task
so earlier system versions can use networking too. When an older worker
supplies only the route, the provider can still connect to explicit IP
addresses. A Home-only boot with
the bundled Bedrock leaves the NIC unconfigured.

```mermaid
flowchart LR
    Loader[Initial Linux image] --> Init --> Home
    Loader --> DHCP[Sleeping DHCP task]
    Grant[QUIC role or stored Bedrock handoff] -->|Wake| DHCP
    DHCP -->|Address and default route| NIC[NAT NIC]
    DHCP -->|Holds a lease| UDP[UDP device]
    Provider[QUIC provider] -->|Asks for the route| UDP
    UDP -->|Answers once the lease is held| Provider
    Caller -->|Connection request| Provider
    Provider -->|First flight, after the answer| NIC
```

Init moves the UDP Channel to the provider and connects the caller to it
with a separate Channel. The provider holds
RECV on the service and the caller holds SEND. Each CONNECT carries its
own reply Channel. A caller may delegate its service capability.
Connection and stream handles may also move
through ordinary Garden Channels.

The boot client can reserve one private reconnect clock with `WAIT_RETRY`
before sharing the connection service. The request has only its operation
and reply Channel. The successful offer gives SEND and RECV on the clock.
Send a four-byte little-endian delay of 1–3,200 milliseconds and wait for
an empty `WAIT_RETRY/OK` offer on its reply direction. One arm may be
outstanding. An arm with a wrong byte count, an out-of-range delay or an
overlapping deadline closes the clock. Arm messages carry no capabilities.
The G channel runtime discards a message with an unexpected attachment
before the provider sees it. A second reservation receives AGAIN while the
clock is held. Ordinary connection
load cannot occupy its queue or its place in the dispatcher’s deadline calculation.

The UDP endpoint sends and receives one `sys_udp_datagram` per message. Its
eight-byte header contains kind, a port in native byte order, and four IPv4
address octets. Up to 1,452 bytes follow, including zero for an empty
datagram. Oversized incoming packets are discarded whole. A full Bedrock
mailbox pauses reception. A full mailbox or Linux send buffer returns `SYS_E_FULL`.
The IPv4 socket sets Don't Fragment. If Linux rejects a send of at most
1,200 bytes with EMSGSIZE, the device returns a header-only
`SYS_UDP_PATH_TOO_SMALL` event for that destination. The provider stops its
connections to that peer.
A `sys_udp_route` asks when datagrams have somewhere to go, and the same eight bytes come
back once as the answer. Every cell can read up to 256 bytes of kernel entropy per `SYS_OP_RANDOM` call.
The final receive capability's release closes the socket.

## Caller contract

All fields have Garden's little-endian C layout. The operation and status
are unsigned 32-bit values. Requests set status to zero. Each response
echoes its operation. DRAIN and INTERRUPT have no response and can interrupt an
outstanding input wait. Keep one outstanding request expecting a reply on each connection or
stream, including across delegates. A request initially refused by
`MSG_SEND` stays with the caller. A closed response Channel ends the
corresponding conversation. The precise offsets and limits live in
[cell/quic.h](../cell/quic.h).

| Endpoint | Request | Result |
| --- | --- | --- |
| Service | CONNECT with a fresh reply Channel | Connection endpoints after certificate chain, validity, DNS name, handshake and ALPN checks succeed. |
| Service | CONNECT_OPEN with a private 32-byte scope and 1–256 replay-safe prefix bytes | The provider opens stream 0 and delivers its prefix once. The first OPEN on the verified connection returns that stream. |
| Connection | OPEN | Endpoints for a locally initiated bidirectional stream, or AGAIN at the stream limit. |
| Connection | OPEN_UNI / ACCEPT_UNI | Open a local unidirectional stream, or accept a peer unidirectional stream. ACCEPT_UNI waits up to 200 ms before returning AGAIN. A one-way INTERRUPT wakes it early and still delivers any queued stream. |
| Connection | DRAIN | One-way, valid through connection closure. Stop receiving new datagrams and finish input waits using queued streams, bytes, FIN and resets. Pending and future ACCEPT_UNI and WAIT_READ return DRAINED when no input is available. CLOSE can then carry the application result. |
| Connection | ACCEPT | Endpoints for a peer-initiated bidirectional stream, or AGAIN while none is pending. |
| Stream | WRITE with 1–2,048 bytes | OK accepts all bytes into the send window. AGAIN accepts zero. Retry the same bytes. |
| Stream | READ | OK carries 1–2,048 bytes. AGAIN means no bytes ready. EOF follows the final byte. |
| Stream | WAIT_READ | Same ordered read as READ. Waits for data, EOF or reset for up to 200 ms, then returns AGAIN so the caller can service other channels. |
| Stream | INTERRUPT | One-way. Finish a pending WAIT_READ with AGAIN. If the reply is already on its way, leave it alone. Always consume the original reply before issuing another request. |
| Connection | CLOSE | Sends an application close with the supplied little-endian 62-bit code in a u64. The connection and stream endpoints then close. |
| Stream | SEND_STATUS | Observe the local send direction. OK means open, EOF means locally finished, STREAM_RESET means canceled and INVALID means receive-only. |
| Stream | FIN | Ends local writes after the accepted bytes. Reads continue. |
| Stream | RESET | Abandons both directions. A peer's reset of one direction is reported on that direction. |

OPEN and OPEN_UNI return AGAIN while a [limit on streams](#stream-capacity)
is reached, and LOST once the connection is gone. They never return INVALID
for lack of room. No message says when there is room again, so retry after
releasing a stream or after a delay.

When all 32 stream endpoints are issued and a matching peer stream is
queued, ACCEPT_UNI returns INVALID during DRAIN. After peer closure, both
ACCEPT and ACCEPT_UNI return INVALID under the same conditions, or LOST
when no stream of the requested type is queued. The caller can release an
issued endpoint and retry the accept to receive the queued stream.

A stream's local send buffer remains valid until the peer acknowledges its
bytes. Reading consumes bytes and advances both stream and connection flow
control. Dropping a live stream abandons it. Dropping a live connection ends
its streams. On connection loss the provider discards packet keys and
recovery state. Issued receive endpoints can still read their contiguous
buffered bytes. They report EOF after all bytes through FIN, STREAM_RESET
for a reset and LOST for incomplete input. A STOP_SENDING already processed
remains observable through SEND_STATUS. A retained endpoint counts toward
the same limit of 32 until its caller drops it.

If incoming peer streams were awaiting ACCEPT or ACCEPT_UNI at connection
loss, the connection keeps its slot until the caller accepts the last one
or drops the connection. Otherwise loss frees the slot immediately. Closing
the service leaves established connections usable.

The provider sends datagrams of at most 1,200 bytes. The handshake deadline
is five seconds, counted as [the route allows](#boot-and-authority), and the
advertised idle timeout is thirty seconds.
Certificate dates use the guest’s host-synchronized wall clock.

An all-zero peer address requests an IPv4 lookup from the DHCP resolver.
Up to four dials can wait for DNS. The provider queries distinct hostnames
in arrival order and shares each answer among callers for that name,
ignoring ASCII case. A matching NXDOMAIN completes those calls with LOST.
For NOERROR the provider follows the CNAME chain. If it finds no IPv4
address and the authority section has an SOA covering the final name,
it reports LOST and lets the next name proceed. A referral leaves the lookup
pending. Each successful dial verifies its own TLS connection. The AP and
CDN can resolve independently once Garden has its lease.
The provider sends a recursive A query with a 1,232-byte EDNS(0) UDP
payload limit. If the resolver reports FORMERR without OPT, it retries the
same question once without EDNS, with a fresh transaction ID and the
original deadline. A matching truncated reply ends CONNECT or CONNECT_OPEN
immediately with LOST. Anonymous HTTP/3 read origins require an ASCII DNS
hostname that the certificate can authenticate with a DNS subjectAltName.
Base validation rejects IPv6 literals and hosts whose final label is a
decimal or hexadecimal IPv4 number, including shortened IPv4 spellings.
[DNS negative answers](https://www.rfc-editor.org/rfc/rfc2308.html#section-2.2) ·
[EDNS(0) OPT](https://www.rfc-editor.org/rfc/rfc6891.html#section-6.1) ·
[URL host parsing](https://url.spec.whatwg.org/#ends-in-a-number-checker)

The G echo client takes the same address, name, ALPN and DER arguments
as an AP client. The harness fills them in for each boot.
[G client example](../src/tests/quic_echo.g) · [G bindings](../src/std/quic.g) ·
[Native measurements](measurements/quic-native.md).

## Native G provider

Init delivers three typed handles to `sys.quic.main`. In wire order these are SEND on UDP,
RECV on UDP, and RECV on the service. The provider reads kernel entropy with `randombytes`. There is one receive coroutine per issued endpoint. The dispatcher
alone changes connection state. A generation on each receive event keeps a
closed endpoint's last event from acting on the next user of its slot.

```mermaid
flowchart LR
    Caller[Caller cell] -->|Channel requests| Dispatcher[G dispatcher]
    Dispatcher -->|Stream operations| Streams[Stream windows and byte offsets]
    Network[UDP Channel] -->|Packets and route| Dispatcher
    Dispatcher -->|Earliest deadline| Wait[G select]
    Wait -->|Timed scheduler wait| Ring[WAIT then CLOCK]
    Ring -->|Time after WAIT| Wait
    Wait -->|Input or timeout| Dispatcher
    Dispatcher -->|Datagram and time| Transport[QUIC packet engine]
    Transport <--> TLS[Authenticated TLS 1.3 handshake]
    Transport <--> Recovery[ACK ranges and NewReno recovery]
    Transport <--> Streams
    Transport -->|Protected datagram| Network
```

Each turn services due reconnect, transport, stream and DNS work before
taking one input. A steady supply of packets therefore cannot postpone a
timeout. The dispatcher waits in G’s `select` until the earliest deadline
or the next input. With no deadline, `until None` leaves the cell’s WAIT untimed. No expiry uses a slot in the UDP queue.

The client uses TLS 1.3 AES-128-GCM/SHA-256. For Garden AP connections the
ClientHello offers one group, X25519MLKEM768, with fresh X25519 and ML-KEM-768
keys. The client share occupies 1,216 bytes and the server share 1,120.
Both can span QUIC Initial packets. For other ALPNs, including public
HTTP/3 reads, the G client offers X25519 and P-256 with independent scalars.
It uses rejection sampling for P-256. [TLS group encoding](https://datatracker.ietf.org/doc/html/rfc10024#section-4.1)

With a certificate trust anchor the G client verifies ECDSA P-256, ECDSA
P-384 or Ed25519 credentials and offers signature schemes 0x0403, 0x0503
and 0x0807. Each ECDSA signature, in a certificate or CertificateVerify,
pairs P-256 with SHA-256 or P-384 with SHA-384. [CA/Browser Forum Baseline Requirements 7.1.3.2.2](https://cabforum.org/working-groups/server/baseline-requirements/requirements/) It accepts a
directly pinned leaf or a chain to a supplied DER anchor, with at most four
intermediates. It checks DNS SAN, certificate validity, issuer constraints
and the server's CertificateVerify and Finished before offering a connection.
A DNS wildcard may occupy the entire leftmost label. Garden has no TLS
client credential. During a full handshake it answers a server certificate
request with an empty Certificate and Finished. AP account authentication
uses the application protocol.
Peers
requiring RSA signatures or certificate revocation checks fall outside this
profile. Unknown critical extensions and unsupported policy or name constraints
cause certificate validation to fail. [TLS 1.3 compliance requirements](https://www.rfc-editor.org/rfc/rfc8446.html#section-9.1)

The operator supplies the AP’s ML-DSA-65 public key. The profile tool
hashes its 1,974-byte DER SubjectPublicKeyInfo with SHA-512. The QUIC
trust-anchor field carries the eight ASCII bytes `GRDNPIN1` followed by
the 64-byte digest. The G client compares the certificate’s full DER
SubjectPublicKeyInfo to this fingerprint and offers only
ML-DSA-65 for CertificateVerify. The leaf must match
the configured DNS name and pass the server usage and validity checks. TLS
then verifies the server’s signature over the handshake transcript. Replacing
the anchor with a pin, or changing the pin, invalidates existing resumption
tickets and early data. A development instance selects its endpoint and trust
anchor once per boot. Distribute the pin through an authenticated channel,
restart the instance and provision the pin before signing in. The profile
tool rejects a changed endpoint or anchor on a running instance before
depositing an account key.
[ML-DSA public key encoding](https://www.rfc-editor.org/rfc/rfc9881.html#section-4) ·
[ML-DSA in TLS](https://datatracker.ietf.org/doc/html/draft-ietf-tls-mldsa-06#section-3)

QUIC Retry tokens are bounded at 1,100 bytes. The packet engine validates
the Retry tag, repeats the original ClientHello under fresh Initial keys,
and binds the Retry source CID to the peer's TLS transport parameters.
CONNECT_OPEN can resume TLS using a session ticket and fresh key agreement
under the ALPN's policy. An AP ticket is eligible for resumption and early
data only if its original connection used X25519MLKEM768.
[Migration and acceptance criteria](pqc_plan.md#1-garden-to-ap-quic)
The provider caches up to eight tickets in memory. A cache
entry binds the private caller scope, server name, port, ALPN, and trust
anchor. The ticket and the original certificate chain both limit its
lifetime. At the certificate check, the provider sets a monotonic deadline
of ten minutes or the remaining chain validity, whichever is shorter.
Renewed tickets inherit that deadline. Only the supplied prefix can travel
in a 0-RTT packet. Cached flow-control limits must permit that prefix.
While offering early data, the client applies the remembered peer idle
timeout, with a floor of three probe timeouts and a five-second handshake
deadline. The authenticated handshake supplies the new idle timeout.
The provider returns connection and stream capabilities after verifying
the server Finished. The AP caller supplies only its 41-byte Resume
frame as the prefix. Join and PUT open their own streams after admission.
On a cold connection or declined early data the provider sends the prefix in 1-RTT.
TLS HelloRetryRequest remains unsupported. [QUIC and TLS](https://www.rfc-editor.org/rfc/rfc9001.html#section-4.6)

### Stream capacity

Four things bound how many streams are open. The first to run out decides,
and OPEN returns AGAIN for each of them.

| Bound | Limit |
| --- | --- |
| The peer's stream credit | Whatever it advertises |
| Descriptors | 128 streams of our own and four of the peer's, for each of four connections |
| Memory | 6 MiB of [pages](../src/std/quic/pool.g) shared by all connections and unread data |
| Endpoints | 32 issued streams across the provider |

The last is a temporary ceiling of the dispatcher. An issued stream holds
two Channels and a reader coroutine alongside the connections, dials and
retry clock. The transport alone ran 44 streams on one connection.

After [native records grow on demand](cells_plan.md#capacity-inside-one-cell),
test more than 32 issued streams with enough peer credit. Keep the guard
until the provider can admit the whole stream or return AGAIN without
exhausting the cell. Include reader stacks, handles, unread tails after
disconnect and promised bytes. Check that control traffic progresses
under pressure and capacity returns after close. Peer credit and the
provider's memory budget still apply.

Received bytes wait in 2 KiB pages taken when data arrives. Credit is a
promise to store what the peer sends, so the provider reserves the pages
before it advertises the credit. A connection starts with 1 MiB. A stream
starts with a 16 KiB window, which doubles up to 256 KiB each time the peer
fills it. A window grows into at most half of the credit that no stream has
been promised.

```mermaid
flowchart LR
    Pool["Page pool<br/>6 MiB"] -->|1 MiB reserved| Credit[Connection credit]
    Credit -->|16 KiB promised| New[Each open stream]
    Credit -->|half of what is left| Busy[A stream that fills its window]
    Pool -->|16 KiB more| Extra[Another stream when credit is all promised]
    Extra --> Credit
    New & Busy -->|caller reads| Credit
```

Every open stream keeps 16 KiB of that credit, as does each stream the peer
may still open. Streams whose callers stop reading therefore cannot use up
what control and the others need. When the credit is all promised, another
stream reserves 16 KiB more. The added credit stays with the connection
until it closes, because QUIC cannot take it back.

A stream accepts up to 8 KiB before it sends. It keeps two pages for this
and borrows the others, so when memory is short a write still fits. A sent
STREAM frame moves to the packet engine, which retains it until its ACK. A
full 2,048-byte write fits two STREAM frames when credit permits.

Return credit every 16 KiB on a stream and every 16 KiB across streams.
Return connection credit sooner when at most 256 KiB remains. A connection
that is lost gives back its credit and packet state at once. Its unread
bytes stay in their pages, and in one of the 32 endpoints, until the caller
reads or drops them. If too little memory is left for a connection's first
1 MiB, CONNECT returns AGAIN.
[Memory and throughput](measurements/quic-stream-memory.md) ·
[AP workload](../ap/guest.md#opening-a-provider-service)

### Packet recovery

RFC 9002 recovery tracks at most 128 in-flight packets per
connection across three packet number spaces. The dispatcher sends at most
ten packets per connection before scheduling its next wake.
A connection can spend ten pacing tokens across turns. Before the first
RTT sample a token returns every 100 µs. Then divide the smoothed RTT
by the number of whole maximum datagrams in the congestion window,
with a one-nanosecond floor. Each in-flight packet costs one token,
including short ones. Pure ACKs are free. A PTO probe may still go
through a closed window. The independent byte and packet limits apply
even when a late wake has restored all ten tokens.

The [client conformance table](quic-conformance.md) maps RFC obligations to evidence,
profile limitations and open checks. Use a built checkout for the vectors and independent peers.

```sh
gmake quic-vectors
gmake quic-echo QUIC_PROVIDER=_build/apps/quicprovider.g.bin
gmake quic-echo QUIC_PROVIDER=_build/apps/quicprovider.g.bin QUIC_CASE=pqc
```

For sustained throughput, `gmake quic-echo QUIC_CASE=stream` echoes
4 MiB using a 256 KiB stream and 512 KiB connection window at the Go
peer. Compare with `QUIC_CASE=bulk` at 4 and 32 KiB respectively.
Read CONNECT and verified bytes per second separately in the guest log.

Two opt-in cases use the stream peer windows. Run
`gmake quic-echo QUIC_CASE=upload` for a 256 KiB warmup and a 32 MiB
upload. The peer checks each byte and FIN before issuing the final receipt.
Divide 32 MiB by the guest interval through receipt and EOF. It includes
the separately printed drain. `QUIC_CASE=mixed` adds a second stream,
with 512 sequential one-byte echoes before the timed upload and one
after each 64 KiB accepted. The caller pauses bulk writes for each probe.
The provider can still have data in flight. These are nearest-rank
percentiles of round trips on the guest clock.

After a build, `gmake quic-bench` runs both endpoints in one cell, starting
with established keys. It verifies 8 MiB through packet protection, recovery
and flow control, first returning feedback after one packet, then after up
to eight. Only the outer elapsed time uses the guest clock. Advancing the
protocol clock 1 ms per turn isolates execution cost from pacing and I/O.

For cutover, the 256 KiB verified echo must deliver at least 128 KiB/s.
Peak resident memory for the provider's Linux process must stay at or
below 64 MiB. Qualify peak memory on the bulk peer and with four concurrent
connections. These budgets and the method for reading the kernel's
high-water mark are recorded in the [native measurements](measurements/quic-native.md).
The [hybrid handshake measurements](measurements/pqc-ap-quic.md) compare
packet sizes, connection time and peak memory on the same guest and peer.

[Native transport](../src/std/quic/transport.g) · [Caller dispatch](../src/sys/quic.g) ·
[Packet protection](../src/std/quic/crypto.g) · [Handshake](../src/std/quic/handshake.g) ·
[Recovery](../src/std/quic/recovery.g) · [Streams](../src/std/quic/streams.g).
