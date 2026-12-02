# Immutable blobs

Garden seals a local blob from staged bytes and metadata. Its ID is the
SHA-256 of the canonical descriptor, which includes the payload digest.
`sys.fs` verifies the whole body when pinning a retained blob. A pin
then serves bounded range reads. The current local record store keeps
sealed blobs after a pin is released.
[Seal and read](file_system.md#local-seal-and-read) · [Stored format](store.md#private-records-and-local-blobs)

The provider streams signed-in uploads to its backing volume and issues a
retention receipt after syncing the verified contents. Committing the receipt
releases the upload pin. Reader and offline-use pins have separate lifetimes. Large media also need a way
to fetch and verify ranges without first reading the whole object. Representation
of blob-backed G slices and their lifetime are open. Source closures
already have their own pins and whole-object verification.
[Remote retention](file_system.md#remote-retention) · [Source sharing](sharing.md#follow-one-hash)
