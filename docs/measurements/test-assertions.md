# 2027-01-01, direct test assertions, six local runs

How much of the time goes to the scripted conversation? I built six
programs at `24fdfb2ca` and again with the [owner checks](../system.md#judging-a-test)
and the shorter mock wait. All six remained runnable in the compiler
suite. Both sets passed its comparisons. All 25 declared lines remain,
with the mock duration now reported in milliseconds.

| Test, in run order | Before (ms) | After (ms) |
|---|---:|---:|
| actors | 12 | 3 |
| lend | 63 | 28 |
| cell_wait | 66 | 16 |
| compiler.printers | 18 | 2 |
| llm_talk | 30,520 | 1,020 |
| home_link | 43,074 | 43,136 |
| Total in the six roots | 73,753 | 44,205 |

One sample per program per build, with other work on the Mac. These are
Bedrock's wall times for cell 0. The six commands including startup and
shutdown took 77.034 s before and 46.603 s after, excluding builds.
Only the mock stalled reader got 500 ms instead of 30 s. The difference
in that test accounts for 29.5 s. Home's timers stayed the same.

Apple M5 Max (Mac17,7), macOS 27.3.1, 16 KiB pages. Garden Linux 7.3.3,
4 KiB pages, four vCPUs, 2 GiB, EL0 without nesting. Set
`GARDEN_TEST_JOBS=2` and use a disposable `GARDEN_PROFILE`. Run
`gmake -j2`, build each `tests.<name>.main` with `tools/build-app.sh`,
then run each binary alone with `./run.sh incognito=1` in the order
above. The first launch attempt used a window option and was rejected
before boot. The table covers the headless runs only.
