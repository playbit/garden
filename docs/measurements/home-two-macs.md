# 2026-12-29, a small edit shown in Home on another Mac

For step 1 of [pairing](../pairing_plan.md#steps). Two installed Gardens on two
Mac minis share a project over a Thunderbolt cable. One person saves a digit.
The other has the same file open in a Text Editor. **The new text is on
the other screen 108 to 124 ms after the save, at the median.** The cable
adds nothing that shows: two Gardens on one Mac take 103 to 128 ms.

Each cell is p50 / p90 / max of 30 edits in milliseconds, nearest rank. The first
edit after opening the file is apart. The passes ran in this order.

| | Anna to Ben | first | Ben to Anna | first |
|---|---:|---:|---:|---:|
| Two Macs | 109.8 / 123.3 / 131.1 | 115.1 | 108.3 / 124.8 / 130.0 | 105.1 |
| Both on pbmini1 | 112.7 / 149.6 / 158.1 | 121.4 | 127.5 / 156.2 / 160.0 | 123.9 |
| Both on pbmini2 | 102.8 / 111.5 / 124.8 | 93.9 | 115.8 / 128.4 / 133.9 | 99.6 |
| Two Macs again | 111.7 / 130.4 / 145.3 | 117.8 | 123.5 / 138.4 / 143.1 | 103.7 |

A program that waits for the same file and reads it had it after [33 ms at the
median](live-link-visible-first.md) on these Macs. The two don't start and end
at the same points, so the difference is not Home's cost alone. This entry doesn't
split it up.

## What the time holds

From just before `garden input` sends Command-S to the end of the first
`garden tree` that has the new text. So it includes starting two command-line
programs. The test looks again and again, and one look takes 7 to 19 ms, so a
number can be too high by about one look. It says when Home has laid
the text out, not when a display shows it.

The two clocks are compared before and after the edits, with the quickest of 200
questions over the cable, 0.09 to 0.10 ms there and back. In the first pass Ben's
clock went from 0.6 ms ahead to 0.6 ms behind. The mean of the two is
used, so that pass may be off by 0.6 ms.

## Setup

Two Apple M4 Pro minis, pbmini1 with macOS 27.0.1 and pbmini2 with 27.2, 16 KiB
Mac pages. Garden 955cd0d3d, EL0 cells, the installed boot entry and disk,
without a window. TCP between the two peer ports. Other agents and CI use both
Macs: the one-minute load was 2 to 22 on 14 cores, and other virtual machines ran
on pbmini1. Take the tails with care.

`python3 tests/home-two-macs.py --measure --edits 31`, as in the [build and run
guide](../running.md#projects-shared-between-two-macs).
