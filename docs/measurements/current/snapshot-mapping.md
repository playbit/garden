# Snapshot mapping and notification

On the quieter M5 Max removing commit diagnostics reduced the median boot mean
from 1,431 to 1,070 µs, faster in 21 of 24 pairs. Mapping through the first
reads of 32 blocks took 1,961 µs under the writer and 58.5 µs shared.

- [Dec 14, commit diagnostics](../commit-diagnostics.md)
- [Dec 14, revision delivery](../revision-latency.md)
- [Dec 13, revision pins](../revision-pins.md#snapshot-mapping)
