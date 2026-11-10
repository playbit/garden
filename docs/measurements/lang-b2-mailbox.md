# 2026-11-09, lang B2, mailbox Channels and SPAWN

docs/mailbox.md 10, the numbers the note asks for before and after the
ABI change. Apple M5 Max, macOS 27.2, the Garden image (Linux 7.3.3)
under Virtualization.framework with nested virtualization, 4 KiB host
pages, the memory display; each app alone in its boot, three boots where
the table says so. Before: `main` at fbb040a, the note merged, the code
not yet. After: this change, rebased onto K4 steps 3 to 5 (#24). Between
them an interleaved A/B on one machine state, `main`'s build and this
one booted turn and turn about from two checkouts, since the before
boots ran on a quieter machine than the after ones.

| Measure | Before | After |
|---|---|---|
| `apps/ping` with `apps/pong`, standing, ns per round trip | 109,183 / 102,274 / 100,951 | 107,103 / 106,259 / 107,168 |
| the same, counted: a `MSG_RECV` of one credit pushed before each WAIT in both cells | not possible | 109,068 / 108,879 / 109,475 |
| ping and pong, exits per cell | 2,016 and 2,008 for 1,000 round trips: two a round trip each | 4,029 and 4,009 for 2,000 round trips: two a round trip each, standing or counted; the pull costs no exit |
| `apps/hello`, sync, ns per round trip | 28,882 / 28,813 / 28,837 | 29,499 / 30,158 / 31,503 |
| `apps/hello`, batched, ns per op | 31 / 31 / 31 | 32 / 36 / 35 |
| `apps/hello`, exits | 1,001,035 | 1,001,035 |
| `apps/hello` on the head after the review's fifth round (the port's life by its endpoint's count; `serve` with its one compare a slot since round 4), three boots | | 29,474 / 29,378 / 29,496 sync, 33 / 32 / 33 batched, 1,001,035 exits, on the afternoon's machine; round 5's reviewer saw 28,875 and 31 on a boot of its own |
| the A/B, hello sync, `main` then this change, three turns | 31,206 then 30,134; 30,032 then 30,701; 30,748 then 31,210 | the same spread either way: the doorbell path is what it was, one scan of the table per doorbell |
| the A/B, hello batched, ns per op, `main` then this change | 33 then 32; 32 then 35; 33 then 35 | and against the PR's base after the review's fixes, three more turns: 32 then 33; 32 then 33; 33 then 33. Both builds sit at 32 to 35 where the morning's quiet boots gave 31; the differences are at the measure's resolution, a nanosecond an op from integer milliseconds over a million ops, and `serve`'s op loop is what it was but for one compare a slot since the review's fourth round, a refused pull remembered for the doorbell (the final head's boots below) |
| the A/B, ping and pong, `main` then this change | 108,841 then 105,801 standing and 107,967 counted; 105,289 then 101,547 and 102,553 | |
| `apps/clicker.g` beside the compositor, `input=apps/clicker.input frames=250` | 16 message lines, frame 200 `dc8f576116b3719d`, the font `45c95ab2b1a3d2f4` | the same lines word for word but for the `t` times, which shift by the boot's start of `sv` as they always have; the same nine states in the same order; frame 200 `dc8f576116b3719d`; the font `45c95ab2b1a3d2f4`; two of 242 frames differ from the C clicker's boot by a state beginning a frame earlier or later, as between any two boots |
| the clicker, exits | C 532 and `.g` 530 (A6e) | C 532 and once 677, `.g` 532 three times and once 677: the WAITs a boot needs, one per frame whose FRAME was not there already, vary between boots, in C as in the language |
| `apps/rects` alone, frames 1 to 3 | `a595d1d4f6dd2afa` | `a595d1d4f6dd2afa`, on `main`'s build and this one in the A/B |
| `apps/slide`, frames 121 and 122 | `73e2fa96e5793556` | `73e2fa96e5793556` |
| `apps/spawn`: from the parent's `SPAWN` to the child's first instruction, `CLOCK` on both sides | | 3,538 to 3,892 µs over six, booted; 4,248 and 5,504 µs loaded through the gateway |
| `apps/channel`, exits | 29 | 242: the test is eight times the test it was, 129 of the doorbells the pending bound's drain |
| `apps/spawn` after the review's fixes: the drop into a child asleep in WAIT, then an exit holding another's handle | | a `stopped` line for the child after the drop and another after the parent's exit line, then `all cells exited`, three boots the same (the slot's index in the line is the first free one, 1 on every boot so far, not a property of the test); before the fix of `sv_cell_stop` the same run ended as a false deadlock |

The pull costs no exit: a `MSG_RECV` pushed with `hcall_push` goes out
with the `WAIT`'s doorbell, so a counted round trip is the same two
doorbells per cell as a standing one, which the exit counts show to the
one. Hello's numbers after sit where `main`'s do in the A/B, and both sit
above the morning's before boots by the machine's state, not the ring:
the first cut of this change emitted a credited receiver's `CLOSED` from
a second scan of the capability table at every doorbell, and hello showed
it; folded into the one scan that finds the oldest message, the cost is
gone. The clicker's transcript and frames are the C clicker's, through a
READ-only ring whose tail the compositor now tells in each `FRAME`.
