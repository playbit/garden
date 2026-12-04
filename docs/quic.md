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
    participant S as Supervisor
    participant P as Host peer
    S->>I: UDP Channel
    I->>Q: UDP Channel and service endpoint
    I->>A: Service endpoint
    A->>Q: CONNECT with identity, trust and reply capability
    Q->>S: Datagram and loss deadline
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
the UDP Channel. The lease comes later: the Mac's DHCP server gave one
tens to hundreds of milliseconds after boot, and within milliseconds only
when another VM already had it running.

So a provider asks the UDP device for its route when it starts, and
writes no packet until the device answers. It takes connection requests
meanwhile, and a connection's handshake timeout runs from its request. The
device answers at once when no lease is awaited or one is held, and
otherwise when the task's lease arrives. A datagram sent with no route is
still lost, as on the wire, and the transport retransmits it: that is what
a lease lost later costs. Timers continue to run.

The task owns the NIC across supervisor restarts. Time spent paused counts
toward finite leases. If the VM resumes after expiry, it reacquires the
address. Routine clock corrections preserve the remaining lease.
Before executing a different stored supervisor, the loader wakes the task
so earlier system versions can use networking too. When an older worker
supplies only the route, the provider can still connect to explicit IP
addresses. A Home-only boot with
the bundled supervisor leaves the NIC unconfigured.

```mermaid
flowchart LR
    Loader[Initial Linux image] --> Init --> Home
    Loader --> DHCP[Sleeping DHCP task]
    Grant[QUIC role or stored supervisor handoff] -->|Wake| DHCP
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
before the provider sees it. The C provider drops the attachment and closes
the clock. A second reservation receives AGAIN while the clock is held. Ordinary connection
load cannot occupy its queue or its place on the provider's UDP timer.

The UDP endpoint sends and receives one `sys_udp_datagram` per message. Its
eight-byte header contains kind, a port in native byte order, and four IPv4
address octets. Up to 1,452 bytes follow, including zero for an empty
datagram. Oversized incoming packets are discarded whole. A full supervisor
mailbox pauses reception. A full Linux send buffer returns `SYS_E_FULL`.
A `sys_udp_timer` replaces the endpoint's one-shot monotonic deadline.
Zero disarms it. Expiration echoes the armed deadline, so the caller can
recognize an event already queued before a replacement. A `sys_udp_route`
asks when datagrams have somewhere to go, and the same eight bytes come
back once as the answer. Every cell can read up to 256 bytes of kernel entropy per `SYS_OP_RANDOM` call.
The final receive capability's release closes the socket and timer.

## Caller contract

All fields have Garden's little-endian C layout. The operation and status
are unsigned 32-bit values. Requests set status to zero. Each response
echoes its operation. Keep one outstanding request on each connection or
stream, including across delegates. A request initially refused by
`MSG_SEND` stays with the caller. A closed response Channel ends the
corresponding conversation. The precise offsets and limits live in
[cell/quic.h](../cell/quic.h).

| Endpoint | Request | Result |
| --- | --- | --- |
| Service | CONNECT with a fresh reply Channel | Connection endpoints after certificate chain, validity, DNS name, handshake and ALPN checks succeed. |
| Service | CONNECT_OPEN with a private 32-byte scope and 1–256 replay-safe prefix bytes | The provider opens stream 0 and delivers its prefix once. The first OPEN on the verified connection returns that stream. |
| Connection | OPEN | Endpoints for a locally initiated bidirectional stream, or AGAIN at the stream limit. |
| Connection | ACCEPT | Endpoints for a peer-initiated bidirectional stream, or AGAIN while none is pending. |
| Stream | WRITE with 1–2,048 bytes | OK accepts all bytes into the send window. AGAIN accepts zero. Retry the same bytes. |
| Stream | WRITE with an empty body and no attachments | OK offers WRITE_MEMORY. Earlier providers recognize WRITE and return INVALID, leaving the stream open for inline writes. |
| Stream | WRITE_MEMORY with a u32 byte count and one readable Memory capability | Copies the first 1–65,536 bytes into the send window. OK accepts the entire count. AGAIN accepts zero. |
| Stream | READ | OK carries 1–2,048 bytes. AGAIN means no bytes ready. EOF follows the final byte. |
| Stream | WAIT_READ | Same ordered read as READ. Waits for data, EOF or reset for up to 200 ms, then returns AGAIN so the caller can service other channels. |
| Connection | CLOSE | Sends an application close with the supplied little-endian 62-bit code in a u64. The connection and stream endpoints then close. |
| Stream | FIN | Ends local writes after the accepted bytes. Reads continue. |
| Stream | RESET | Abandons both directions. A peer's reset of one direction is reported on that direction. |

A stream's local send buffer remains valid until the peer acknowledges its
bytes. Reading consumes bytes and advances both stream and connection flow
control. Dropping a live stream abandons it. Dropping a connection ends its
streams. Loss of the connection closes all its endpoint pairs and releases
transport state. Closing the service leaves established connections usable.

The C provider implements WRITE_MEMORY. A caller may refill its Memory as
soon as the operation returns OK. The provider drops the received capability
on every result and retains its own copy for retransmission. The blob
publisher reuses one 64 KiB window per active upload. The G provider answers
INVALID to the empty query and the publisher continues with inline writes.

The temporary provider limits each cell to four connections, each with four
outgoing and four incoming streams. Each stream has a 512 KiB receive ring.
The connection advertises 4 MiB of receive credit and the four connections
reserve 16 MiB in total. A READ returns up to 2,048 contiguous bytes and
advances the ring without moving unread data.
[Receive-window measurements](measurements/public-blob-reads.md#download-receive-window)

Each stream can queue 64 KiB for transmission. Its send ring starts at 64 KiB and
can grow fourfold at a time to hold up to 16 MiB through acknowledgment.
The cell can map 48 MiB of additional send rings across all streams. This
includes superseded mappings until the peer acknowledges every byte sent
from them. A stream that reaches the budget uses its current ring and
returns AGAIN while it is full. The transport libraries have a separate
24 MiB arena for packet bookkeeping, TLS and recovery. The 16 MiB ceiling
covers the 10.4 MiB in flight needed for 2.5 Gbit/s at a 35 ms round trip.
[Send-window measurements](measurements/public-blob-reads.md#upload-send-window)

The provider transmits packets of at most 1,200 bytes. The handshake deadline
is five seconds and the advertised idle timeout is thirty seconds. No early
data is sent. Certificate dates use the guest's host-synchronized wall clock.
The provider accepts P-256 ECDSA and Ed25519 server credentials. DNS
verification requires a matching subjectAltName. A wildcard can occupy
the whole leftmost label. A caller can supply the exact self-signed DER
leaf used by the local AP.

An all-zero peer address requests an IPv4 lookup from the DHCP resolver.
Up to four dials can wait for DNS. The provider queries distinct hostnames
in arrival order and shares each answer among callers for that name,
ignoring ASCII case. A matching NXDOMAIN completes those calls with LOST.
For NOERROR the provider follows the CNAME chain. If it finds no IPv4
address and the authority section has an SOA covering the final name,
it reports LOST and lets the next name proceed. A referral leaves the lookup
pending. Each successful dial verifies its own TLS connection. This lets AP
discovery and sign-in start together while Garden waits for its lease.
Both providers send a recursive A query with a 1,232-byte EDNS(0) UDP
payload limit. If the resolver reports FORMERR without OPT, they retry the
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
[G client example](../src/tests/quicecho.g) · [G bindings](../src/std/quic.g) ·
[Dependency pins and licenses](../deps/quic/README.md) ·
[Measured image, heap and transfer costs](measurements/quic-cell.md).

## Native G provider

The G provider is `sys.quic.main`. It receives the same service requests
and returns the same connection and stream capabilities as the temporary
provider. Init delivers three typed handles at startup. In wire order these are SEND on UDP,
RECV on UDP, and RECV on the service. The provider reads kernel entropy with `randombytes`. There is one receive coroutine per issued endpoint. The dispatcher
alone changes connection state. A generation on each receive event keeps a
closed endpoint's last event from acting on the next user of its slot.

```mermaid
flowchart LR
    Caller[Caller cell] -->|Channel requests| Dispatcher[G dispatcher]
    Dispatcher -->|Stream operations| Streams[Stream windows and byte offsets]
    Network[UDP and timer capabilities] -->|Packets and deadlines| Dispatcher
    Dispatcher -->|Datagram and time| Transport[QUIC packet engine]
    Transport <--> TLS[Authenticated TLS 1.3 handshake]
    Transport <--> Recovery[ACK ranges and NewReno recovery]
    Transport <--> Streams
    Transport -->|Protected datagram| Network
```

The client uses TLS 1.3 AES-128-GCM/SHA-256. For Garden AP connections the
ClientHello offers one group, X25519MLKEM768, with fresh X25519 and ML-KEM-768
keys. The client share occupies 1,216 bytes and the server share 1,120.
Both can span QUIC Initial packets. For other ALPNs, including public
HTTP/3 reads, the G client offers X25519 and P-256 with independent scalars.
It uses rejection sampling for P-256. [TLS group encoding](https://datatracker.ietf.org/doc/html/rfc10024#section-4.1)

With a certificate trust anchor the G client verifies P-256 ECDSA or Ed25519 credentials. It accepts a
directly pinned leaf or a chain to a supplied DER anchor, with at most four
intermediates. It checks DNS SAN, certificate validity, issuer constraints
and the server's CertificateVerify and Finished before offering a connection.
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
the server Finished.
On a cold connection or declined early data it sends the prefix in 1-RTT.
The temporary C provider supports the same operation using 1-RTT.
TLS HelloRetryRequest remains unsupported. [QUIC and TLS](https://www.rfc-editor.org/rfc/rfc9001.html#section-4.6)

The native provider holds four connection slots, four locally initiated and
four peer-initiated stream slots per connection, and twelve
simultaneously issued stream endpoints across its dispatcher. The stream
service reports AGAIN at the admission limit. Each stream buffers 8 KiB of
incoming data and 8 KiB waiting to send. Once the packet engine accepts a
STREAM frame it retains the bytes for retransmission. Each stream can track
128 frame acknowledgments, covering 115.5 KiB with 924-byte payloads.
RFC 9002 recovery tracks at most 128 in-flight packets per
connection across three packet number spaces. The dispatcher sends at most
ten packets per connection before scheduling its next wake.

Use a built checkout for the RFC vectors and the independent peer.

```sh
gmake quic-vectors
gmake quic-echo QUIC_PROVIDER=_build/apps/quicprovider.g.bin
gmake quic-echo QUIC_PROVIDER=_build/apps/quic.bin
```

The C provider also supports a growing send window and bulk Memory writes.
Run its capability-specific checks with `gmake quic-echo QUIC_CASE=sendwindow`
and `gmake quic-echo QUIC_CASE=memorywrite`. Each accepts the same
`QUIC_PROVIDER` override.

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
