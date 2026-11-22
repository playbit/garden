# Temporary QUIC dependencies

The QUIC cell links the IETF QUIC v1 transport in ngtcp2 and the TLS 1.3
handshake, X.509 verification, AEAD and cryptographic random generator in
wolfSSL. The cross-build uses the Garden cell target, Clang and lld.
`gmake` fetches both tagged source archives, checks their SHA-256 digests
before extraction and compiles the selected sources with the cell flags
and `-Os`. The release pins and digests are in [build.mk](build.mk).

For peer-initiated streams, ngtcp2 1.26.0 notifies the cell only of the
stream named on the wire. QUIC also opens lower-numbered streams of the
same type. To let a caller write first on such a stream, the cell uses
this pinned release's internal stream allocation and ID tracking. The
host interoperability suite exercises the case with a server that waits
for the caller's first write. [QUIC stream IDs](https://www.rfc-editor.org/rfc/rfc9000.html#section-2.1)

| Dependency | Upstream release | License |
| --- | --- | --- |
| ngtcp2 | [1.26.0](https://github.com/ngtcp2/ngtcp2/tree/v1.26.0) | [MIT, copyright 2016 ngtcp2 contributors](https://github.com/ngtcp2/ngtcp2/blob/v1.26.0/COPYING) |
| wolfSSL and wolfCrypt | [5.9.4](https://github.com/wolfSSL/wolfssl/tree/v5.9.4-stable) | The source headers specify GPLv3 or later. Upstream also offers a commercial license. [COPYING](https://github.com/wolfSSL/wolfssl/blob/v5.9.4-stable/COPYING) · [LICENSING](https://github.com/wolfSSL/wolfssl/blob/v5.9.4-stable/LICENSING) |

The extracted source trees under `_build/deps/quic` retain the upstream
notices. Each object is compiled and linked inside the transport cell.
The caller ABI contains Garden Channel messages and capabilities.

The client verifies ECDSA P-256 and Ed25519 certificates. The Ed25519 configuration builds verification and public-key import.

The port reserves a shared 2 MiB allocation pool for TLS and transport.
Allocation returns NULL when the pool cannot satisfy a request. Freeing
coalesces neighboring free extents, and cell exit releases the pool.
The port supplies certificate time using Garden's wall clock. wolfSSL's
Hash_DRBG requests seeds from the provider's `quic_seed` hook.
[integration settings](include/user_settings.h) · [allocator and clock](port.c)
