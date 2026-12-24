# Native G builds, M5 Max

In ten pairs on identical stores, median cold Home builds took 46.76 s
with the installed compiler and 1.85 s with G. Hello took 1.12 s and
0.83 s. The G compiler's first verified hits took 337 and 301 ms
respectively. Keep the installed compiler selected. The G runtime's
compare and fill loops exceeded the proposed 10% regression budget.

In the earlier N6 and N7 run a verified local hit was faster in all
160 pairs.

With shared restores, median checked-input to flat binary time for Home
went from 457.63 to 452.85 ms in 20 pairs. This excludes the front end.

- [Dec 24, installed compiler qualification](../native-installed.md)
- [Dec 18, shared epilogues](../native-epilogues.md)
- [Dec 17, N6 and N7](../native-qualification.md)
- [Earlier runs](../native-apps.md)
