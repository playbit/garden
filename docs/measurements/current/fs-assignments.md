# Filesystem replay, projecting each prefix, M4 Pro EL0

For 1,024 assignments to one file the median fell from 110.07 to
51.36 ms. With eight files alternating metadata and body changes
it fell from 156.77 to 119.97 ms. This excludes archive reads,
publication and transport.
[2026-12-25, projecting every prefix](../fs-assignments.md)
