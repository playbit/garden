# The pairing handshake

What two Gardens say to each other before either trusts the connection between
them. [The plan](pairing_plan.md) says what it is for and what comes next.
[Home](home.md) uses it between two Gardens that [`garden link`](kvts.md#projects-on-one-port)
joins. Two AI models have reviewed it. It still needs a review by a human cryptographer
before it goes on a network.

Afterwards each end holds keys that only the two of them know, and one of these
is true:

- **Meeting.** Two people saw the same four symbols, and both said so. Each Garden
  then has the same 32-byte pair secret.
- **Known.** Each proved that it has a pair secret from an earlier meeting.

[The module](../src/std/pair.g) has no network in it. It takes the other end's
message and gives the next one. [How to test it](running.md#the-pairing-handshake).

## What it protects

**The attacker** owns the network. They read, change, hold back, repeat and make up
messages, call any Garden and answer any call, as often as they like and several at once.

**They can't** read or change DATA, be taken for a Garden that is known, or get two people
to see the same symbols more often than chance. That is one in 16.7 million for each two
attempts to meet, one at each end, that are open at the same time. With three attempts at
each end, one after the other, that is at most five such pairs.

**This rests on** SHA-256, HMAC, AES-GCM, X-Wing and HPKE, on fresh random bytes, on two
Gardens that nobody else reads, on people who compare all four symbols, and on
[the carrier](#what-the-carrier-must-do).

**It doesn't hide or prevent:**

- Two Gardens being kept apart, or a connection being cut. The end of a connection
  isn't authenticated, so nothing may take a close to mean "complete".
- Sizes and times, whether a caller wants to meet, and whether it was known. The time an
  answer takes may tell how many Gardens an end knows.
- Which of several Gardens answers a call that somebody passes on to them.
- A person comparing with the wrong screen. The symbols carry no name.
- Anything after a pair secret is stolen. Whoever has it can pose as either end to the
  other, sit between them and see where both are, until both forget it. Recordings from
  before stay closed, and other pairings are safe.

## Messages, version 1

One end is **called** and the other is the **caller**. The transport carries whole
messages, in order.

| | From | Bytes | Content |
| --- | --- | ---: | --- |
| COMMIT | called | 33 | version byte 1, then a hash of what REVEAL will show |
| ANSWER | caller | 1,249 | the caller's public key and nonce, then 1 to meet or 0 to prove a pairing |
| REVEAL | called | 2,417 | her public key and nonce, then a box with secret *a* |
| OPENING | caller | 1,442 | a box with secret *b*, then the first record |
| record | either | 17 to 16,400 | see [Records](#records) |

```mermaid
sequenceDiagram
  participant A as Called
  participant B as Caller
  A->>B: COMMIT
  B->>A: ANSWER, to meet or to prove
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

The called end refuses an ANSWER that asks to meet unless its person is waiting for that when
ANSWER arrives. So nobody sees its key, and with it the symbols, for a meeting that can't
happen. A caller that wants to prove a pairing and knows nobody ends at COMMIT.

## Values

`||` joins bytes and `\0` is a zero byte. Text is ASCII. H is SHA-256 and MAC(key,
message) is HMAC-SHA-256.

Each end draws 192 fresh random bytes for each handshake, never uses them again, and
erases them when its keys are made:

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
follows the ciphertext. A direction ends with record 16,777,216 (2^24), inside what TLS 1.3
allows AES-GCM for one key. The directions count separately. An end that would send or take one more
ends the connection.

| Kind | | Body |
| ---: | --- | --- |
| 1 | MEET | 256 zero bytes |
| 2 | PROOFS | eight values of 32 bytes, in random order: a proof for each Garden the caller knows, at most eight, and random bytes for the rest |
| 3 | PROOF | the called end's proof for the pair secret that matched |
| 4 | APPROVE | nothing |
| 5 | DATA | 0 to 16,383 bytes |

- OPENING holds MEET if ANSWER asked to meet, and PROOFS if not. OPENING has one length.
- A meeting is complete at an end that has sent APPROVE and received it. Only then
  does it hand out the pair secret.
- A known caller is accepted when one of its eight values is the proof that the
  other side of a known pair secret would make. The caller accepts PROOF the same way. If
  several match, the last in the receiver's own list counts.
- An end's own list of known Gardens has at most eight. Each has a side of 1 or 2 and a secret
  that isn't all zeros. It is checked with every message received, in a meeting too, and any other list ends
  the handshake.
- Until the meeting is complete or the proof accepted, no end sends DATA, and one that
  receives it ends the handshake.

**The random order.** A receiver can't check it. Garden's own is part of the
[test vectors](../tests/fixtures/pair/vectors.go), and everything in it counts from 0. X is the first 320 bytes of
SHAKE256(random bytes 160 to 191). Slot *i* starts as X[32*i* .. 32*i*+32]. Take the list
0 to 7, and for each *i* from 0 to 7 swap entry *i* with entry *i* + (w mod (8 − *i*)),
where w is the 8-byte number at X[256+8*i*], highest byte first. The proof for the
*n*th known Garden goes in the slot that entry *n* names.

## What the carrier must do

The carrier is whatever moves the messages and shows the page. The module can't see
these, and the chance above depends on the first four.

1. **Three attempts, then the page closes**, and says that somebody may be interfering. One
   count covers calling and being called. Count an attempt as soon as the other end can know
   the symbols, and not when it ends: at the called end when `take` first returns with `shown`
   true, and at the caller when ANSWER goes out.
2. **One meeting at a time**, called or calling. Give `take` an `open` that is true only while the
   page is open and no other meeting is unfinished. End the one there is when the page closes.
   This also keeps a Garden from meeting itself.
3. **One press, one call to meet.** Never try again without a press.
4. **Show symbols only at stage ASKING.** Only a person's press may approve. An agent's never does.
   Once symbols were on the screen and that meeting ends, take no other before a person
   presses, somewhere else than where they agree. Otherwise somebody in the middle can end
   a meeting just before a press on **They Match** and put their own symbols there.
5. **Set time limits** on an unproven connection and on symbols on a screen. Check a message's
   length before setting memory aside for it.
6. **Pairing again adds.** Otherwise one lost APPROVE leaves two Gardens with different secrets.
   - Store the new secret beside the old one, later in the list, and only then send DATA. Each
     end sends some as soon as it can. Until it is stored prove nothing, whatever the call
     says it is for.
   - Delete the old one when DATA arrives under the new one, or a later call proves the new one.
     A call that proves the old one deletes nothing. Whoever stole it could undo the pairing.
   - Keep one unproven new secret for a Garden. The next pairing replaces it, and Forget
     removes both.
   - Both count toward the eight. Refuse to pair again when the list is full.
   - If a secret may be stolen, forget it first.
7. **`who` is an index** into the list that went with that message, and -1 after a meeting.
8. **Never fall back** to an older version because a newer one failed.
9. **Another use of the pair secret** needs a label of its own, as here.

## Why it is so

- **The hash goes first.** Somebody in the middle needs both screens to show the same 24
  bits. They have to choose the key they show each end before that end has shown
  its own, so one try succeeds once in 16.7 million.
- **The caller's person pressed.** The called end is the first to know the symbols, and
  could hang up and hope for better ones. So a call to meet needs a press, and both pages
  count attempts.
- **ANSWER says why.** A friend's Garden calls every candidate to look for Anna. Without
  the last byte that looks like somebody who didn't like the symbols, and
  three friends would close her page. An attacker who clears the byte can no longer meet.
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
