# 2026-11-06, M1 step 7, ping and pong, and the ISA baseline

Same machine and image as M1 step 6. Cells are now compiled for the
baseline (`-march=armv8.2-a+fp16+dotprod+rcpc+crypto -ffp-contract=off`)
and `sv` writes the ID registers before a vCPU runs (cell/sys.h, the
`SYS_ID_*` masks and values).

Message round trip (docs/m1.md section 3): ping sends one byte, pong's
`WAIT` completes, pong sends one byte back, ping's `WAIT` completes. Each
side is two doorbells per round trip, and the scheduler switches cells
twice; 1,000 round trips, timed by ping with `CNTVCT_EL0`.

| Run | ns per round trip | ping exits | pong exits |
|---|---|---|---|
| 1 | 116,021 | 2,016 | 2,009 |
| 2 | 115,887 | 2,020 | 2,009 |
| 3 | 115,765 | 2,016 | 2,012 |

About four nested exits per round trip at about 29 µs each: the message
path adds nothing measurable to the exit cost. pong's count is two per
round trip plus its setup, so it was never run while it waited
(acceptance 6).

The ID registers a cell sees (apps/idregs, acceptance 7), the host's
values on the left:

| Register | Host (VZ guest on the M5 Max) | Cell |
|---|---|---|
| `ID_AA64PFR0_EL1` | `0x1101000010110111` | `0x1100000010110111` (DIT off) |
| `ID_AA64PFR1_EL1` | `0x0000000000000001` | `0x0000000000000000` (BTI off) |
| `ID_AA64ISAR0_EL1` | `0x0221100110212120` | `0x0000100010211120` |
| `ID_AA64ISAR1_EL1` | `0x0010221100211002` | `0x0000000000100001` |
| `ID_AA64ISAR2_EL1` | `0x0000000000000010` | `0x0000000000000000` |
| `ID_AA64MMFR0_EL1` | `0x000010000f100022` | unchanged |
| `ID_AA64MMFR1_EL1` | `0x0000100011312020` | `0x0000000011212020` (PAN 2, AFP off) |
| `ID_AA64MMFR2_EL1` | `0x1001001100001011` | `0x0000001000001011` (LSE2, TTL, E0PD off) |

`apps/hello` with the baseline and the new compile flags: 28,905 ns per
synchronous round trip, 31 ns batched, 1,001,033 exits: unchanged.
