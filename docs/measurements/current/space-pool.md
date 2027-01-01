# Space pool bookkeeping, 1,024 units

5,984 bytes for a single publisher and its plan, including 168 bytes for
verified parent pointers. 60 KiB pool tables. Streaming removes 24 KiB of
block descriptors and 128 KiB from the store. Each window is 32 bytes and a
pin reserves 12,488 bytes. A resident node adds 24 bytes to 20 KiB. A pending
edit costs 200 bytes plus shared path state. 204 KiB backed at 1,026 edits.

With the pool full, 0 of 6 → 16 of 16 boots of `tests/poolroom` had room for
block 0, their pins and their edits.

- [Dec 31, store records](../store-record-reclaim.md)
- [Dec 16, upper walks](../upper-walk.md)
- [Dec 16, frozen verification](../frozen-verification.md)
- [Dec 14, prepared publication](../bedrock-publication.md#work-and-memory)
- [Dec 14, streaming](../streamed-replacements.md#scratch)
- [Dec 13, revision pins](../revision-pins.md#metadata)
- [Dec 13, Space edits](../space-edits.md#metadata)
- [Dec 13, dirty queues](../dirty-pool.md#bookkeeping)
- [Dec 12, live writes](../live-writes.md#bookkeeping)
- [Dec 12, per-Space pending blocks](../persistent-memory.md)
