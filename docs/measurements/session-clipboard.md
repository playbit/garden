# 2026-11-25, session clipboard, ring and first mapping

[EL0 on the M5 Max](README.md#november-2026-mac-setups).

Three alternating pairs booted stock tests/hello on disposable stores,
first with the capability-loan image and then with the session clipboard
image. The headless boots exercise the ordinary path with the virtual
clipboard absent. Each cell completed one million synchronous NOPs and
one million batched NOPs. The guest pool reported one first block access
per boot.

| Per boot | Capability loans | Session clipboard |
|---|---|---|
| Synchronous round trip, ns | 36,175 / 42,298 / 28,837 | 39,332 / 33,179 / 38,097 |
| Batched op, ns | 38 / 51 / 28 | 45 / 33 / 44 |
| First mapping under lock, µs | 272 / 340 / 296 | 288 / 282 / 214 |

The host also ran desktop acceptance tests during these boots. The table
records that spread. Clipboard transfer latency was not measured.
