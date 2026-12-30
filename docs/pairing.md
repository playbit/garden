# The pairing handshake

What two Gardens say to each other before either trusts the connection between
them. [The plan](pairing_plan.md) says what it is for and what comes next.
**Nothing in Garden uses it yet.** It needs a review by a cryptographer before
it goes on a network.

Afterwards each end holds keys that only the two of them know, and one of these
is true:

- **Meeting.** Two people saw the same four symbols, and both said so. Each Garden
  then has the same 32-byte pair secret.
- **Known.** Each proved that it has a pair secret from an earlier meeting.

[The module](../src/std/pair.g) has no network in it. It takes the other end's
message and gives the next one. [How to test it](running.md#the-pairing-handshake).

## Messages, version 1

One end is **called** and the other is the **caller**. The transport carries whole
messages, in order.

| | From | Bytes | Content |
| --- | --- | ---: | --- |
| COMMIT | called | 33 | version byte 1, then a hash of what REVEAL will show |
| ANSWER | caller | 1,248 | the caller's public key and nonce |
| REVEAL | called | 2,417 | her public key and nonce, then a box with secret *a* |
| OPENING | caller | 1,442 | a box with secret *b*, then the first record |
| record | either | 17 to 16,400 | see [Records](#records) |

```mermaid
sequenceDiagram
  participant A as Called
  participant B as Caller
  A->>B: COMMIT
  B->>A: ANSWER
  A->>B: REVEAL
  Note over B: Has the symbols
  B->>A: OPENING, with MEET or PROOFS inside
  Note over A: Has the symbols
  alt Meeting
    A->>B: APPROVE, once her person agrees
    B->>A: APPROVE, once his person agrees
  else Known
    A->>B: PROOF
  end
  Note over A,B: DATA from here on
```

Anything not described here ends the handshake: another length, version or kind, a
message out of turn or repeated, a public key that ML-KEM or X25519 refuses, or a
check that fails. That end then forgets its keys and says nothing about why. The two APPROVEs
may come in either order. Compare hashes and proofs in constant time.

## Values

`||` joins bytes and `\0` is a zero byte. Text is ASCII. H is SHA-256 and MAC(key,
message) is HMAC-SHA-256.

Each end draws 192 fresh random bytes for each handshake and never uses them again:

| Bytes | Use |
| --- | --- |
| 0 to 31 | seed of its key pair |
| 32 to 63 | its nonce |
| 64 to 95 | its secret: *a* for the called end, *b* for the caller |
| 96 to 159 | randomness of the box it seals |
| 160 to 191 | hides how many Gardens it knows |

**Key pair.** X-Wing (ML-KEM-768 with X25519,
[draft-connolly-cfrg-xwing-kem-11](https://datatracker.ietf.org/doc/draft-connolly-cfrg-xwing-kem/11/)).
The seed is the private key, and the public key is 1,216 bytes: 1,184 of ML-KEM
and 32 of X25519. An X25519 result of all zeros is refused, which the draft doesn't ask for.

**Box.** Seals 32 bytes to a public key with an `info` text. It is one HPKE
message ([RFC 9180](https://www.rfc-editor.org/rfc/rfc9180.html), base mode) with
KEM `0x647a`, HKDF-SHA256 (`0x0001`) and AES-256-GCM (`0x0002`). `info` is both the
HPKE info and the associated data. The box is a version byte 1, then the 1,120 bytes
that HPKE calls `enc` (1,088 of ML-KEM, 32 of X25519), then 48 bytes of ciphertext and tag. Of its 64 random
bytes the first 32 are the ML-KEM message *m* and the rest the X25519 private key.

**Hash in COMMIT.** H(`"garden.pair.v1 commit\0"` || called public key || called nonce)

**Transcript.** Each value covers everything before it.

- T1 = H(`"garden.pair.v1 transcript\0"` || COMMIT)
- T2 = H(T1 || ANSWER)
- T3 = H(T2 || called public key || called nonce)
- T4 = H(T3 || box in REVEAL)
- T5 = H(T4 || box in OPENING)

The `info` of a box is `"garden.pair.v1 box\0"` followed by T3 in REVEAL and by T4 in
OPENING.

**Symbols.** The first 24 bits of H(`"garden.pair.v1 symbols\0"` || T3), as four
numbers of 6 bits, highest bits first.

**Keys.** With P = MAC(T5, *a* || *b*), a key is MAC(P, label || `0x01`):

| Label | Key |
| --- | --- |
| `"garden.pair.v1 called\0"` | for records from the called end |
| `"garden.pair.v1 caller\0"` | for records from the caller |
| `"garden.pair.v1 secret\0"` | the pair secret, if this is a meeting |

**Proof.** MAC(pair secret, `"garden.pair.v1 proof\0"` || side || T5). The side is one byte: 1 for
the Garden that was called when the two met, 2 for the one that called. It stays the
same whoever calls later.

## Records

AES-256-GCM with the key of its direction. The nonce is four zero bytes and the
record's number in that direction, eight bytes with the highest first, from 1. The one in
OPENING is the caller's number 1. There is no associated data. The plaintext is a kind byte and a body, and the 16-byte tag
follows the ciphertext.

| Kind | | Body |
| ---: | --- | --- |
| 1 | MEET | 256 zero bytes |
| 2 | PROOFS | eight values of 32 bytes, in random order: a proof for each Garden the caller knows, at most eight, and random bytes for the rest |
| 3 | PROOF | the called end's proof for the pair secret that matched |
| 4 | APPROVE | nothing |
| 5 | DATA | 0 to 16,383 bytes |

OPENING holds MEET or PROOFS. Both have the same length, so somebody listening can't
tell a first meeting from a later one.

- The called end refuses MEET unless its person is waiting for one. It takes PROOFS at any
  time.
- A meeting is complete at an end that has sent APPROVE and received it. Only then
  does it hand out the pair secret.
- A known caller is accepted when one of its eight values is the proof that the
  other side of a known pair secret would make. The caller accepts PROOF the same way.
- Until the meeting is complete or the proof accepted, no end sends DATA, and one that
  receives it ends the handshake.

**The random order.** A receiver can't check it. Garden's own is part of the
[test vectors](../tests/fixtures/pair/vectors.go), and everything in it counts from 0. X is the first 320 bytes of
SHAKE256(random bytes 160 to 191). Slot *i* starts as X[32*i* .. 32*i*+32]. Take the list
0 to 7, and for each *i* from 0 to 7 swap entry *i* with entry *i* + (w mod (8 − *i*)),
where w is the 8-byte number at X[256+8*i*], highest byte first. The proof for the
*n*th known Garden goes in the slot that entry *n* names.

## Why it is so

- **The hash goes first.** Somebody in the middle needs both screens to show the same 24
  bits. They have to choose the key they show each end before that end has shown
  its own, so one try succeeds once in 16.7 million.
- **The caller's person pressed.** The called end is the first to know the symbols, and
  could hang up and hope for better ones. So it never calls, and a call needs a press. The
  called end says when its key has gone out (`shown`), so its page can count calls that
  ended there.
- **Two boxes.** Somebody in the middle can leave the public keys alone, so that the symbols
  match, and put a box of their own in the place of each. Then each end has one secret
  that they don't know, and the two ends have different keys.
- **The symbols don't cover the boxes.** Whoever seals last could try many boxes until
  the symbols fit.
- **Sides.** Without them, somebody could connect a Garden's call to that same Garden, and it
  would accept its own proof.
- **A proof covers T5.** One from another connection is worth nothing here.
- **Fresh keys each time.** A pair secret stolen later doesn't open recorded traffic. Whoever
  has it can pose as either end to the other until both forget it.
