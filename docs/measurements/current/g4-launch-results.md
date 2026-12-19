# G4 launch results on M5 Max

Two launches reused one slot. Keeping both Cells used 19,456 bytes of
reserved records and took a median of 5.614 µs per launch for registration,
wiring and completion in the comparison fixture. Taking the previous
occupant on reuse used the same space and took 19.775 µs with the
experimental combined take. Host contention was substantial.
The production table uses 18,944 bytes after recording the role with
each launch, saving 3,712 bytes from the original tables.

- [Dec 18, collecting reused launch slots](../g4-launch-results.md)
