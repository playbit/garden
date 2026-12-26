# Source pack v2

Milestone 13 shares the closure of one function, constant or namespace.
Each direction of an ordered duplex conversation supports one outgoing
request at a time. A local retry
chooses a fresh nonzero 64-bit ID. The provider serves only published pins.
For interoperability, [the two Pong exchanges](../lang/test/source-pack-v2.hex)
give one complete frame per line in hex, `>` toward the provider. The model
test compares the fixture byte for byte.

```mermaid
sequenceDiagram
    Recipient->>Provider: GET(id, root)
    Provider->>Recipient: ASSETS batches for reachable Blob IDs, if any
    Provider->>Recipient: OFFER batches for the closure
    Recipient->>Provider: WANT bitmap for the whole inventory
    Provider->>Recipient: PACK selected records in inventory order
    Provider->>Recipient: END
    Recipient->>Recipient: Reconstruct closure and match both inventories
    alt Offline Add
    Recipient->>sys.fs: Retain each public blob by its Blob ID
    sys.fs->>Blob provider: Fetch missing payloads
    sys.fs-->>Recipient: All payloads verified and durable
    else On-demand run
    Recipient->>sys.fs: Resolve descriptors and retain whole v1 assets
    end
    Recipient->>Recipient: Commit the requested pin
```

All integers are unsigned little-endian. A frame is at most 4096 bytes,
including its 10-byte header (version u8 = 2, type u8, request ID u64).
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
| 7 ASSETS | 1–32 entries of 32-byte Blob ID |

ASSETS precedes the first OFFER. Send at most 60 distinct entries, strictly
increasing bytewise across frames. A closure without blob constants starts with
OFFER. The receiver derives both inventories from the closure at END and
requires exact membership before asking
the filesystem to fetch anything. An empty REFUSED ends the attempt.

A Blob ID is the public blob locator, SHA-256 of the 64-byte filesystem descriptor:
`GRDNBLB1`, the little-endian u64 length, sixteen zero bytes for the two
timestamps and the raw SHA-256. A v2 descriptor uses `GRDNBLB2` and the SHA-256 of the ordered chunk manifest in the same fields. The separate retained blob protocol carries
the payloads. Source packs carry neither payload bytes
nor author filesystem IDs, file IDs, private descriptor IDs or keys.
[Blob descriptor](store.md#private-records-and-local-blobs) · [Sharing and retention](file_system.md#sharing-and-retention)

## Namespace roots

A function or constant hash selects just its reachable source. A namespace hash
selects one [kind-2 object](store.md#the-source-graph), its ordered
definitions and everything they reach. All use the same GET and
inventory checks. Older receivers refuse root kinds they do not support,
including a constant on versions that require a function for a definition.

The namespace must have at least one bound definition and no child
namespaces or binary entries. The receiver verifies that the definitions
belong to the same namespace and match its ordered names and hashes. It
restores free comments and order, verifies bindings, checks the resulting
tree and retains all its Blob IDs. Publication and Add accept all three roots.
For an on-demand run the root must be a [function](source.md#sharing-source-by-hash).

## Backpressure on the direct byte link

One WANT can produce a whole pack. Both ends may be publishing while
fetching, so each [Source cell](../apps/source.c) must keep reading
when its [peer port](kvr.md#3-the-replicator) fills. It keeps the refused
fragment and subsequent bytes in order, retries on ROOM and frees each
block as the port accepts its last byte. The AP has its own transport.

```mermaid
sequenceDiagram
    participant A as Source A
    participant P as A's peer port
    participant B as Source B
    B->>A: WANT for A's program
    A->>B: WANT for B's program
    A->>P: PACK fragment
    P-->>A: AGAIN
    Note over A: Save this fragment through END
    B->>A: PACK for B's program
    P->>B: Earlier bytes drain
    P-->>A: ROOM
    A->>P: Retry saved bytes in order
```

Source pays for this output only under pressure. The limit is ten
2 MiB Memory blocks. Eight cover 8 MiB of objects even if every byte
needs escaping. One covers the record lengths, framing, unused tails
and requests going the other way. One allows for a partly drained
first block. The queue is volatile and a disconnected byte link can
leave bytes pending until a reader returns.

If a publisher cannot allocate or map another block, it keeps the
request ID in cell RAM and sends REFUSED after the queued prefix.
The opening delimiter discards any partial frame. The recipient can
retry with a fresh GET and reuse objects it already verified.

## Inventory limits

Offers start at index zero with the requested root and cover the inventory
in order, without gaps or duplicate hashes. Providers send all batches
before waiting. The order after the root is provider-local. Limits are
16,384 distinct objects and 8 MiB of encoded object bytes per inventory,
including objects the recipient already has. WANT fits in one frame at
2,048 bytes. A peer with the old 1,024-object or 4 MiB limit rejects a
larger offer. The frame shapes and the Pong vectors are unchanged.
An object's maximum is 1,048,535 bytes,
including its kind. Only a namespace root, canonical definition text,
source groups and selectors participate. An invalid exchange fails the attempt. Reconcile
again with a fresh GET after connection loss. The only persistent transfer
state is the verified local cache, pending inventory and pins described in
[the store format](store.md#the-source-graph).

The provider indexes verified hashes in the graph's closure walk
workspace. Each direction keeps its own ordered entries between frames,
36 bytes per object. The recipient sorts a copy of the offered hashes
after the root in graph scratch, rejects duplicates before WANT and
saves that order for comparison with its own walk at END. It buffers
one record, sized for the largest missing object, across PACK boundaries.
The compiler's whole-tree limits and the boot slot's binary limits apply
separately. For a failed transfer, `src status` returns the counters on
stdout and any diagnostic, including a limit hit, on stderr.
