# Immutable blobs

Garden seals a local blob from staged bytes and metadata. Its ID is the
SHA-256 of the canonical v1 descriptor, which includes the whole-payload digest.
A blob's payload digest is checked when it is sealed, imported or
fetched, and where a public blob is read by its ID. The store checks
each 2 MiB block where it is read. A pin checks the descriptor. It then
serves bounded range reads, and maps the whole body into the pinning
cell with no copy made: the store's own blocks, loaded as they are read
and shared by every cell that maps them.
A local put alone stays on disk. A verified retained public copy can be
dropped once the program, reader, mapping and filesystem holds end.
[Seal and read](file_system.md#local-seal-and-read) · [Mapping a whole body](file_system.md#mapping-a-whole-body) · [Stored format](store.md#private-records-and-local-blobs)

The filesystem seals the local copy before uploading. The provider returns
the retained Blob ID after publishing the payload and descriptor. A verified
download at the guest read base supplies the separate evidence for eviction. After an interrupted export, the caller can request it again
and resume from the provider's retained offset. The reboot fixture also
persists a pending job and releases its upload pin when it records the receipt.

Reader and offline-use pins have separate lifetimes. Large public media can be exported under a
[range ID](file_system.md#verified-public-range-reads). An explicit read
verifies and durably caches just the chunks it needs. A mapped
body is a read-only G `str` that lasts until its cell ends. A G blob
constant is a `str` too, read-only for the life of the cell: a public
blob's bytes, mapped through a Space grant when they live in the store.
[Blob constants](lang.md#blobs)
A mapping that a cell can give back sooner is open. Source closures
already have their own pins and whole-object verification.
[Remote retention](file_system.md#remote-retention) · [Source sharing](sharing.md#follow-one-hash)
