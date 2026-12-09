# Immutable blobs

Garden seals a local blob from staged bytes and metadata. Its ID is the
SHA-256 of the canonical descriptor, which includes the payload digest.
`sys.fs` verifies the whole body when pinning a retained blob. A pin
then serves bounded range reads. The current local record store keeps
sealed blobs after a pin is released.
[Seal and read](file_system.md#local-seal-and-read) · [Stored format](store.md#private-records-and-local-blobs)

The filesystem seals the local copy before uploading. It records a retention
receipt once the provider verifies and publishes both the payload and its
descriptor. After an interrupted export, the caller can request it again
and resume from the provider's retained offset. The reboot fixture also
persists a pending job and releases its upload pin when it records the receipt.

Reader and offline-use pins have separate lifetimes. Large media also need a way
to fetch and verify ranges without first reading the whole object. A G blob
constant is a `str` of a public blob's bytes, mapped read-only for the life
of the cell. [Blob constants](lang.md#blobs) Source closures
already have their own pins and whole-object verification.
[Remote retention](file_system.md#remote-retention) · [Source sharing](sharing.md#follow-one-hash)
