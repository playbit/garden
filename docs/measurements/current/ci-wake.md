# Peer wake lateness at 120 Hz, two host test jobs on M4 Pro

During two simultaneous Tests replays on pbmini2, reducing each slot
from 14 to five workers brought the worst wake between forks from
45.12 to 9.73 ms. Across 8,160 deadlines per setting, p99 fell from
14.99 to 3.67 ms and the maximum from 83.08 to 19.43 ms.

- [Dec 18, CI parallelism](../ci-wake.md)
