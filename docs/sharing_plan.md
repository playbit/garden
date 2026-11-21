# Implementing Garden sharing

This step of milestone 13 succeeds when two people sign in with their Playbit accounts,
one sends the source hash of Pong's main function, and the other adds and
runs that exact program in Garden. The immutable references and offline
compiler fixture shipped together. All three tracks below can start from
that baseline. [PR #269](https://github.com/rsms/garden/pull/269) ·
[Sharing design](sharing.md) · [Project milestones](project.md#6-milestones-after-m0)

| Track and kick-off prompt | First peer or test double | Deliverable for integration |
| --- | --- | --- |
| [Pong over garden link](../tools/sharing/pong.md) | Two named Gardens connected by the existing byte relay | A verified, resumable source transfer and offline launch |
| Garden access point | A local Garden AP and two host QUIC clients with test identities | An independently deployable relay, a public protocol and an AP client tested against it |
| [The quic cell](../tools/sharing/quic.md) | A guest client and a standard host QUIC echo server | A certificate-verified, capability-based stream service, followed by its G implementation |

```mermaid
flowchart LR
  A["Pong over garden link"] --> J["Run the same transfer through the Garden AP"]
  B["Garden AP and two host clients"] --> J
  C["Temporary QUIC cell and echo server"] --> J
  C --> G["G QUIC cell passes the same stream tests"]
  J --> X["Repeat two-account Pong acceptance with G"]
  G --> X
```

## Interfaces the three efforts share

- The Pong track owns the peer transfer records. Its engine consumes and
  emits bounded frames for one ordered, duplex conversation. The link driver
  frames the byte stream. The AP client carries the same records in directed
  encrypted messages, splitting and reassembling bounded fragments when
  necessary. A lost conversation terminates the attempt. Resume starts a new
  inventory. Publish the codec and fixture with the first transfer PR.
- The AP track owns the public AP wire format and the peer envelope.
  Specify the ALPN/version, limits, order within a conversation, membership
  snapshot boundary and explicit gap behavior. Supply independent host
  test vectors for routing, source-hash topic derivation and encryption.
  A host client can send synthetic payloads until the Pong codec lands.
- The QUIC track owns UDP access and the cell's connection and stream
  interface. Its first PR records the observable stream contract and tests
  it against an ordinary echo peer. The AP client can use a host QUIC library
  until the guest endpoint is ready. Keep the transport fixtures usable by
  both the temporary cell and G.

## Pong over garden link

1. Factor the traversal exercised by `pong_case` into source-owned code.
   Read from the authored graph plus a replica-local cache. Cover selectors,
   recursive groups, shared dependencies and canonical text. Establish the
   local cache keys and pin lifetime in the store documentation with the
   implementation. Protect interrupted fetches and ensure a local collection
   cannot tombstone a replicated object.
2. Implement the inventory, missing bitmap and packed records. Exercise two
   instances over `garden link` with the peer port explicitly assigned to
   the transfer. The Mac bridge keeps the guest pipe open across socket
   reconnects. Give each attempt a recoverable framing boundary and test
   a cut mid-record, including stale bytes from the earlier attempt.
   Existing replication users keep their peer-port behavior.
   Accept a root only after a local walk and binding check. A truncated
   object, incorrect hash, over-limit frame or interrupted transfer leaves
   the installed roots usable.
3. Materialize a private build tree from the pinned root on the recipient.
   Reuse the Mac SDK build, init cache and start path. The fixture names
   `app.pong.main`. Current CLI helpers accept `apps.*.main` and
   `tests.*.main`. Carry the verified logical name through the build and
   choose the output path locally. This track owns that adapter. The
   dedicated G2 compiler port is a later improvement. [Existing build path](source_plan.md#g2-building-through-the-host)

**Link acceptance.** Start with separate stores and only a root hash on the
recipient. A cold fetch brings the five reachable definitions and their
backing objects. Interrupt after some complete objects, reconnect, and count
zero retransmitted *complete object payloads* already in the cache. Fetch
the edited Pong and show reuse of the renderer and system definitions. Halt
the author, restart the recipient, and run both pins (fixture exits 9 and
10). Record bytes and time for cold, resumed and edited fetches. Removing
one pin and collecting keeps the other runnable. The recipient's existing
`main` continues to name the same commit.

## Garden access point

1. Implement a local Garden-owned AP with a standard server QUIC library.
   Write the public wire specification and a small host client alongside it.
   With two distinct fixture accounts, exercise authentication, join,
   presence, fan-out, a directed reply and encrypted payloads. Force a slow
   reader and a server restart. Check bounded memory and successful rejoin.
2. Implement the production account verifier against the supported Playbit
   identity lookup. Exercise challenge replay, wrong account, revoked
   credentials and the supported sign-in flow with two test accounts.
3. When the cell stream interface is available, the AP track owns the
   Garden-side AP client and the adapter for the Pong transfer. Run two
   Gardens through the relay. AP restart should cost a reconnect and a
   new inventory. The acceptor's pins and verified cache survive.

## The quic cell and the G replacement

1. Expose bounded UDP send/receive with datagram boundaries and peer
   addresses. Check kernel configuration, Mac guest networking, timers,
   entropy and certificate trust. Give only the transport cell the required
   capabilities. Exercise one bidirectional echo stream with a real host
   QUIC server. Pin and record the temporary library, TLS backend, licenses
   and freestanding build cost.
2. Drive the cell through its public interface. Test simultaneous streams,
   receive/send backpressure, half-close, reset, connection loss, peer
   certificate rejection and cleanup when a client exits. Capture memory
   bounds and useful throughput. Hand the AP track a working stream client
   and a reproducible echo test.
3. **Replace the provider behind the same interface.** Drive the G
   transport with packet input, time and simulated loss independent of the
   cell harness. Implement handshake and packet protection, acknowledgements,
   loss recovery and congestion control, then stream delivery and flow
   control. Use RFC vectors, loss/reorder traces and an independent QUIC
   endpoint throughout. Run the identical caller tests against each
   provider during development. Verify certificate failures as well as
   successful connections. Account for any temporary TLS/crypto dependency
   in the G cutover.
4. Ship G when the same AP client can sign in, fetch and resume Pong and
   pass the agreed memory and throughput budgets through it. Remove the
   temporary C provider, its guest TLS/crypto backend, build rules and
   exception in AGENTS.md together. The host AP and interoperability test
   server have independent implementations and release cycles.

## Integration and subsequent work

Start with the temporary cell as soon as the three track deliverables meet.
Use two different Playbit accounts and two separate Garden profiles.
Communicate only the full main source hash. Interrupt a directed pack,
reconnect, finish Add, disconnect the author, reboot the recipient and run
both versions offline. Verify the AP can report routing and presence while
its captured application payloads reveal neither the root hash nor source
text. Repeat with the G provider and the same public wire fixtures.

A subsequent milestone adds a per-store subscription, live committed records
and snapshot catch-up through the existing KV merge path. Test subscribe
during a write, duplicate delivery, a gap and concurrent offline edits,
and compare final roots after reconnect. Published symbols, system boot by
root and large range-readable blobs retain their own acceptance criteria.
[Source milestones](source_plan.md#sharing-and-boot-from-a-source-root) · [Blob design questions](blobs.md)
