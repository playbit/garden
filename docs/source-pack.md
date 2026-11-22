# Source pack v1

Milestone 13 shares the closure of one program. Each direction of an ordered
duplex conversation supports one outgoing request at a time. A local retry
chooses a fresh nonzero 64-bit ID. The provider serves only published pins.
For interoperability, [the two Pong exchanges](../lang/test/source-pack-v1.hex)
give one complete frame per line in hex, `>` toward the provider. The model
test compares the fixture byte for byte.

```mermaid
sequenceDiagram
    Recipient->>Provider: GET(id, root)
    Provider->>Recipient: OFFER batches for the closure
    Recipient->>Provider: WANT bitmap for the whole inventory
    Provider->>Recipient: PACK selected records in inventory order
    Provider->>Recipient: END
    Recipient->>Recipient: Verify local closure and install pin
```

All integers are unsigned little-endian. A frame is at most 4096 bytes,
including its 10-byte header (version u8 = 1, type u8, request ID u64).
The AP can carry the frames directly. The byte link surrounds each frame
with two `c0` delimiters, one at each end. Inside, encode its u16 length
followed by its bytes. Escape `c0` as `db dc` and `db` as `db dd`,
including in the length. Discard an invalid escape, overflow or length
mismatch through the next delimiter. Ignore replies for a superseded ID.

| Type | Payload |
| --- | --- |
| 1 GET | 32-byte SHA-256 root |
| 2 OFFER | total object count u32, starting index u32, then 1–32 entries of 32-byte SHA-256 and encoded size u32 |
| 3 WANT | ceil(total/8) bytes, bit i%8 in byte i/8 requests entry i. Unused high bits are zero. |
| 4 PACK | A nonempty piece of the concatenation of selected records. Each record is encoded size u32 and that many bytes, including the kind. A frame boundary can occur anywhere. |
| 5 END | Empty. Ends the selected records, including an empty selection. |
| 6 REFUSED | Empty. The provider cannot offer this root. |

The receiver requires the advertised hash set to equal the closure it
reconstructs at END. An empty REFUSED is a valid terminal reply.

Offers start at index zero with the requested root and cover the inventory
in order, without gaps or duplicate hashes. Providers send all batches
before waiting. The order after the root is provider-local. Limits are 1024
objects and 4 MiB per inventory. An object's maximum is 1,048,535 bytes,
including its kind. Only canonical definition text, source groups and
selectors participate. An invalid exchange fails the attempt. Reconcile
again with a fresh GET after connection loss. The only persistent transfer
state is the verified local cache, pending inventory and pins described in
[the store format](store.md#the-source-graph).
