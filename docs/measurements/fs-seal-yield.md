# 2026-12-01, filesystem close and coroutine scheduling

On the [M5 Max Garden VM](README.md#november-2026-mac-setups) in EL0
process mode with nesting disabled, two sessions
each issued a publishing close. The first closed a sparse file containing
1 GiB of zeros followed by one byte. The second closed a two-byte file.
With the service from `32e6fdb0`, the large close took the first File ID.
With 2 MiB hash steps and an explicit coroutine yield, the small close took
the first ID. In a second round it also won a contested request receipt.
Both runs used the same client binary, kernel and 256 MiB disk geometry.

The C `tests/hello` control ran one million synchronous NOPs and one million
batched NOPs per boot. These single samples were taken on the shared Mac
with other workloads running. The control exercises the supervisor ring.

| Image | Synchronous, ns/op | Batched, ns/op |
|---|---:|---:|
| `32e6fdb0` | 59,699 | 59 |
| Cooperative filesystem close | 54,196 | 44 |
