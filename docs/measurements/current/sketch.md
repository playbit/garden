# Sketch, M5 Max, 65,280 segments

Medians of 29.24 ms from press to frame, 9.49 ms to commit and 183.06 ms from
main to first frame.

- [Dec 16, Sketch](../sketch.md)

## Unattended launches, M5 Max, offscreen

The full 512 × 512 canvas was still missing after the CLI check and
five more seconds in 3 of 400 native launches on main and 0 of 400
with the select fix. Two C backend launches missed the CLI deadline
and recovered unaided. All 300 showed the full canvas.

- [Dec 18, native select](../native-select.md)
