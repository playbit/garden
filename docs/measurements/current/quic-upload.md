# 32 MiB verified QUIC upload to a native peer

29.61 MiB/s with paired WAIT and CLOCK, 29.62 on #248 and 30.04 on #254,
medians of four balanced M5 Max boots. Provider exits fell from 192,064 on
#254 to 168,088.

- [Dec 30, streams from shared pages](../quic-stream-memory.md), a ratio of 0.98 on a busy machine
- [Dec 13, QUIC wakeups](../quic-wakeups.md)
- [Dec 13, deadlines](../quic-deadline.md)
- [Dec 13, pacing](../quic-pacing.md)
- [Upload and packet engine](../quic-upload.md)
