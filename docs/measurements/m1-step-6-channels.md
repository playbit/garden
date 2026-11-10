# 2026-11-06, M1 step 6, Channels

Same machine and image as M1 step 5. Nothing on the doorbell path
changed; `sv`'s dispatch gained three ops and the drain a delivery path.

| Run | Result |
|---|---|
| `apps/hello` alone | 28,963 ns per sync round trip, 31 ns batched, 1,001,033 exits: unchanged |
| `apps/channel` alone | the whole suite in 59 exits and 4 ms |
| `apps/channel` beside `apps/wait` | channel 61 exits; wait woke on the knock and exited 0 after 4 exits (greeting, WAIT, the wake-up line, EXIT) |
| `apps/readonly` | a level-3 permission fault at the second window, the run ends |
