# Native G builds

For the size and reproducibility of the batch program and installed
worker, see [Dec 28, replacing the compiler](../compiler-replacement.md).

## Kept builds on Raspberry Pi 5

After three saved restarts per build, the edited Tide Clock reopened
with zero jobs. Median launch bounds moved from 175–223 ms to
202–252 ms with run checks. The overlap leaves the cost of deferring
program validation uncertain.
[Dec 29, saved Source runs](../pi5-saved-source.md)

Across three rounds on 8d9f9a8c2, the median launch bounds for an
edited Tide Clock were 1028–1076 ms for the first build and 202–254 ms
after reboot. The service control's bounds were 1014–1081 ms and
194–237 ms respectively.

In a separate retest of the halt fix on 00aa31d8a, the replacement
compiler built the edit once. The clock reopened in 196–250 ms after
a clean restart and 209–259 ms after restoring the original compiler.
Both launches reused saved builds.
[Dec 29, Pi installation grants](../pi5-installation-grant.md)

## What to build for one test

On the M5 Max, a directly named G Hello ran with a 544 KiB initramfs
and 128 MiB configured RAM. The full development archive listed
129.31 MiB of tests. [Dec 29, small images and concurrent builds](../hosted-builds.md)

## Garden's image, M5 Max

A clean default build with 35 G programs takes 28.1 s, and took 50.9 s
through C. After an edit of one test, that test takes 0.9 to 1.0 s, and
took 0.5 s. [Dec 29, Garden's own programs](../native-image-build.md)

## Many worktrees, M5 Max

A second worktree takes all 369 programs from the first with no compiler
VM, for 7.5 host CPU seconds, 6.5 of them to check the programs. It took 5.6
and 7.0 s with ten times more work on the Mac than CPUs. With nothing changed
a run takes 0.8 s on a Mac less busy, and after an edit in one test 2.0 s.
[Dec 29, programs shared between worktrees](../program-cache.md) ·
[Dec 30, many programs checked from one reading](../check-each.md)

## Outside Garden, M4 Pro

A batch of one in the minimal compiler VM built Hello in 2.17 s and Home
in 4.43 s at the median, on a loaded Mac. The 359 roots of `src/`, nine
of them refused, took 37.6 s with one job and 10.9 s with eight.
[Dec 27, minimal compiler VM](../native-seed.md)

Preparing the source in G has since [more than halved a batch of one](source-preparation.md).
One Home now builds in 768 MiB.

Building the compiler itself with the retained seed took 2.18 s after an edit,
and 10.98 s through C. A cold `gmake native-seed` took 19.34 s.
[Dec 29, retained seed](../retained-seed.md)

## Inside Garden, M4 Pro

A cold Home build went from 2.35 to 3.18 s at the median when the compiler
became a program that native G builds. A one-line program still takes
1.21 s, and the compiler's peak memory is within 2 MiB of before.
[Dec 29, the compiler as a program](../compiler-program.md)

Checking the compiler's result for Home takes Source 1.5 ms, 3.5 ms
before it read the result in place. [Dec 29, a result read in place](../compiler-result.md)

From the compiler's end to init having committed Home takes 5.1 ms, down
from 6.7, since both read the compiler's Memory in place. Init holds 1 MiB
less. Whole builds did not measurably change.
[Dec 29, one Memory for a result](../build-result-memory.md)

A first launch reads its binary back from the store. Copying it from init's
checked draft would save 4 ms for Home. Keeping the compiler's output would
save little more and hold 4 MiB for every small program. Neither is in Garden.
[Dec 29, a first launch's object](../first-launch-object.md)

## Compiling on Raspberry Pi 5

After reducing register allocation and parallel copy work, three full
Home compiles took 2.60 s at the median. The same edit before and after
took 4.03 s and 2.60 s. Prepare to review took 7.69 s at the median.
[Dec 25, register allocation](../pi5-register-allocation.md)

In an earlier trial on the 8 GiB Pi, median Home compile and link time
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
