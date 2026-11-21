# Kick-off prompt for the QUIC system cell

Give Garden callers authenticated QUIC connections and reliable streams
through a `quic` system cell. Ship a temporary library-backed provider
first, then replace its guest implementation with G under the same cell
interface. Work on a separate Garden branch from the revision containing
this plan. A standard QUIC echo server on the host is your first peer.

Read `AGENTS.md`, `docs/sharing.md`, the shared interfaces and QUIC track in
`docs/sharing_plan.md`, `docs/concurrency.md` section 8 and `cell/sys.h`.
Inspect `linux/garden.config`, the VM devices in `host/macos/main.swift`,
and how init grants boot Channels. Own the UDP capability, QUIC cell,
caller bindings and transport conformance tests.

Start with a reviewable vertical slice. Try ngtcp2 and a compatible TLS
backend inside the freestanding cell. Drive UDP packets and timers, verify
the server certificate, and echo bytes through a stream capability held
by a second cell. Document the ABI, authority, dependency versions/licenses
and measured cost. Follow the repo's build, hello, measurement and human
review rules for platform changes.

Hand the AP agent a working client example and the stream contract. Exercise
backpressure, half-close, reset, loss, peer verification and cleanup with a
bounded test harness. Use those same tests, RFC vectors and an independent
endpoint to bring up G. Once the unchanged AP client passes the two-account
Pong acceptance with G, remove the temporary guest provider, its dependencies
and their build/policy exceptions. AP service development and Pong transfer
can both proceed while you work.
