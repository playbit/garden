# Replica exploration in the build, M5 Max

`gmake _build/replicas.ok` runs 4,076 scenarios of three replicas in 196 s of
CPU time, 34 s elapsed on a busy Mac. It reaches 75 to 92 % of the lines that
publish, retain, project and send branches, and finds all 14 planted bugs.
[2026-12-26, scenarios a second and coverage](../replica-exploration.md)
