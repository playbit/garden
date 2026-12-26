# 2026-12-25, 96 channels a cell instead of 68, round trips and Home

Mac mini with an Apple M4 Pro, 14 logical CPUs, macOS 27.0.1 and 16 KiB
Mac pages. Otherwise the [usual Garden VM](README.md#november-2026-mac-setups),
EL0 without nesting, one VM at a time with a disposable store. A is
`1e93f4a6d`. B changes only `CO_CHANNELS_MAX` in
[co.h](../../lang/co.h). No samples were discarded.

## Round trips

A and B alternated, and so did which came first. Medians with full
ranges.

| Quantity | Pairs | A, 68 | B, 96 |
|---|---:|---:|---:|
| `tests.ping` between two cells, ns | 8 | 2,976 (2,946–3,023) | 2,976.5 (2,910–3,079) |
| `tests.ping_pong` in one cell, ns | 8 | 20.46 (19.63–21.60) | 20.19 (19.36–21.51) |
| `tests.hello` synchronous NOP, ns | 4 | 1,024.5 (1,023–1,026) | 1,024 (1,021–1,026) |
| `tests.hello` batched NOP, ns | 4 | 5 | 5 |

These programs hold a few channels each, so they show the cost of the
longer table and not of a full one. The table grows by 28 records of
120 bytes, 3,360 bytes of zero-filled memory in every G cell that uses
channels. The binaries of ping, ping_pong, hello and Home keep their sizes.

## What Home holds

The generated C of `sys.home.drawings.main` was changed to print each new
high of live channels, while a script made drawings in an offscreen Home
booted with `network=0 service=0` and the source graph. That Home had no
account, vault or model.

| Open drawings | Channels at most |
|---:|---:|
| 5 | 63 |
| 6, with a limit of 68 | the cell ends |
| 6, with a limit of 96 | 70 |

Each open drawing holds seven channels, so this Home had up to 28 of its
own. By reading the source, one with every optional grant has about 40,
which makes 82 with six drawings. That boot was not measured. Six is the
most windows a desktop can have, since the compositor has room for seven
scenes.

## After main moved to 80

Main has since raised the table to [80 records](fs-sessions.md) for the
file service, and its Clock document added two channels to Home. In the
same offscreen boot at `7ae60f163`, on a busy M5 Max, Home held 29 with no
drawing open and seven more for each, 72 with six. It lives with 80
records too. By reading the source, the vault, account and model bring it
to 79, a model turn to 80, and replies in flight to between 81 and 84.
That boot was not run.

From 80 to 96 is 1,920 bytes a cell. The round trips above are from the
LLVM build. The native runtime looks through every record at each switch.
On the Mac mini at rest, `tests.ping_pong` built natively from two trees
that differ only in the constant, 16 alternating pairs:

| Records | Median (range) |
|---:|---:|
| 80 | 90.5 ns (89.4 to 91.5) |
| 96 | 98.2 ns (97.0 to 99.3) |

## With the Appearance page

The Appearance change adds two channels to the same offscreen Home and one
more while its page is open. Measured with six drawings, that is 74 and
75, and 78 with a model. By reading the source, the vault and the account
make it 82, a model turn 83, and replies in flight 84 to 87. That is past
80, so on 2026-12-26 Rasmus chose 96. The fullest Home was not booted.
