# Native G builds

## Raspberry Pi 5

Across three edits on the 8 GiB Pi, median Home compile and link time
was 3.95 s. Preparing the changed desktop took 8.79 s including the
root build, publication and local review display. All three booted.
[Dec 25, editable Pi desktop](../pi5-native-home.md)

## M5 Max

In ten pairs on identical stores, median cold Home builds took 46.76 s
with the installed compiler and 1.85 s with G. Hello took 1.12 s and
0.83 s. The G compiler's first verified hits took 337 and 301 ms
respectively. The selectable G runtime initially missed the proposed
10% execution budget on compare and fill. After loop rotation and
unrolling, all nine cases met the budget. The installed compiler stays
selected pending integration review.

In the earlier N6 and N7 run a verified local hit was faster in all
160 pairs.

With shared restores, median checked-input to flat binary time for Home
went from 457.63 to 452.85 ms in 20 pairs. This excludes the front end.

- [Dec 24, runtime loops](../native-loops.md)
- [Dec 24, installed compiler qualification](../native-installed.md)
- [Dec 18, shared epilogues](../native-epilogues.md)
- [Dec 17, N6 and N7](../native-qualification.md)
- [Earlier runs](../native-apps.md)
