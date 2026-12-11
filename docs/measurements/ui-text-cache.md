# 2026-12-11, shaped line reuse and wrapping at one width

The kit shares a shaped line by its UTF-8 bytes and normalized weight.
The height and drawing passes use the same row boundaries at the last
width shown. Both builds used Unicode 16.0.0 line breaking. The control
was the T3 tree at `1298a3e8`. The other build added the content lookup
and row cache. Both ran the [T1 workloads](ui-text.md) in the same sitting.

Three alternating pairs of boots per workload on the M1 Max
(MacBookPro18,4, 10 CPUs, 32 GiB), macOS 27.0 (26A428), 16 KiB
host pages. Linux 7.3.3, 4 KiB pages, four vCPUs, 2 GiB, EL0 cells,
no nesting. The M5 Max built the binaries. Both builds ran on the
same image with `incognito=1` and the memory display. Each boot waited for
two seconds with at least 85% idle and no compiler, build, VM or headless
Chrome running. The 18 gates recorded 90.70–96.83% idle, one-minute load
1.99–2.48, and 752,029–752,090 seconds since the last input.

An initial pair stopped when the new hash multiplied beyond a checked
32-bit integer. After widening the product and taking its low 32 bits,
all three complete pairs were rerun from the start.

## Lines shaped

The change in `std.ui.latin.shapes` includes every description pass
for the action. All three pairs gave these counts. The Home script
ran `sys.home.screen` offline at 1280 × 800. The field script ran
`tests.uifields` at 400 × 300 with the caret at byte zero in the first
of five rows. Enter inserted an empty row before the text. Backspace
joined the rows again. Both builds produced the same SHA-256 for the
shown scene nodes and their payloads at every action.

| Home action | Before | After | Field action | Before | After |
|---|---:|---:|---|---:|---:|
| First description | 91 | 58 | Set five rows | 5 | 5 |
| Describe again | 0 | 0 | Describe again | 0 | 0 |
| Collapse sidebar | 56 | 0 | Type a | 1 | 1 |
| Expand sidebar | 91 | 0 | Home | 0 | 0 |
| Open thread menu | 5 | 5 | Enter at byte zero | 6 | 0 |
| Close thread menu | 0 | 0 | Backspace to join | 5 | 0 |
| Describe again | 0 | 0 | Describe again | 0 | 0 |

## Row breaks on an unchanged paragraph

One 600-byte paragraph in a 320-unit window, the repeated ASCII prose
from T1. After one warm description and reconciliation, the probe
ran 128 more. The clock bracketed each `std.ui.latin.wrap` call and
excluded constructing the Unicode break map and emitting packets.
Each time is the median of three per-description means with their range.
Zero means no calls in the measured descriptions.

| Pass | Before, calls | After, calls | Before, µs | After, µs |
|---|---:|---:|---:|---:|
| Height | 14 | 0 | 14.9 (14.6–15.2) | 0 |
| Emit | 14 | 0 | 14.6 (14.5–15.0) | 0 |
