# Native G builds

## Raspberry Pi 5

Across three edits on the 8 GiB Pi, median Home compile and link time
was 3.95 s. Preparing the changed desktop took 8.79 s including the
root build, publication and local review display. All three booted.
[Dec 25, editable Pi desktop](../pi5-native-home.md)

## M5 Max

Garden uses G for development builds. In ten pairs on identical stores,
median cold Home builds took 55.51 s with the LLVM control and 2.04 s
with G. Hello took 1.25 s and 0.94 s. The first authenticated hits with
G took 361 ms for Home and 347 ms for Hello. The compiler payload fell
from 36.53 MB to 3.31 MB. All nine runtime loop cases met the 10%
execution budget after loop rotation and unrolling.
[Dec 25, default development compiler](../native-default.md)

In the earlier N6 and N7 run a verified local hit was faster in all
160 pairs.

With shared restores, median checked-input to flat binary time for Home
went from 457.63 to 452.85 ms in 20 pairs. This excludes the front end.

- [Dec 24, runtime loops](../native-loops.md)
- [Dec 24, installed compiler qualification](../native-installed.md)
- [Dec 18, shared epilogues](../native-epilogues.md)
- [Dec 17, N6 and N7](../native-qualification.md)
- [Earlier runs](../native-apps.md)
