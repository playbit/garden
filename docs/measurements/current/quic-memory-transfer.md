# Protected QUIC memory transfer, eight packets per turn

84.28 MiB/s for both endpoints on one M5 Max core, median of six boots
(57.05–89.42).

- [Dec 30, streams from shared pages](../quic-stream-memory.md), a ratio of 0.55 on a busy machine
- [Dec 14, byte transfers](../g-blit-streams.md)
- [Dec 13, GHASH](../quic-ghash.md)
