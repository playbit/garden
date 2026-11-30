# 2026-11-07, lang A4, apps/hello in the app language

`apps/hello.g` is `apps/hello.c`'s twin: the same program, compiled by
`lang build` to C and then by clang with the cell flags, on the ring
code of the C runtime (docs/lang_plan.md A4; lang/emit.c), built beside
it to `_build/apps/hello.g.bin`.
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups),
[M2 step 9 image](m2-step-9-write-protection.md), `thp_anon=2M:always`. Three
boots per image, one app per boot, both series at this commit.

| Run | `apps/hello.c`, `hello.bin`, 45,233 bytes | `apps/hello.g`, `hello.g.bin`, 45,520 bytes |
|---|---|---|
| sync, ns per round trip | 29,152, 28,983 and 30,241 | 29,365, 31,209 and 30,885 |
| batched, ns per op | 31, 31 and 34 | 31, 35 and 33 |
| exits | 1,001,035 | 1,001,035 |
| `apps/panic` | | the message, then a BRK fault record with ELR in `main`, exit 1 |

Within noise: both spreads sit inside M1's 29 to 34 µs and the exit
counts are equal, since the emitted loops are the C ones, `hcall` per
synchronous NOP with its result compared and `hcall_push` per pushed NOP
with one `hcall_flush` after the inner loop. The image is 287 bytes
larger: the prelude's integer printer and the overflow and bounds
checks. The rest of the apps are unchanged.
