# `tests/hello`, one synchronous NOP / batched NOP

M4 Pro, [Jan 1, native G without limits on tasks and Channels](../native-capacity.md#against-main).
Twelve alternating pairs measured 1,237.5 → 1,247 ns synchronous
and 6 → 6 ns batched, medians.

M4 Pro, [Jan 1, a wait for room in the handle's slot](../room-in-the-handle.md).
Sixteen alternating pairs on a busy Mac measured 1,206 → 1,204.5 ns synchronous
and 6 → 6 ns batched, medians.

M5 Max, [Jan 1, room for a select's cases in its own frame](../select-storage.md#with-records-in-tables-that-grow).
Twelve alternating pairs on a busy Mac measured 1,269 → 1,280.5 ns synchronous,
slower in 6 of them, and 7 → 7 ns batched, medians.

M4 Pro, [Jan 1, native tasks and Channels in tables that grow](../native-record-tables.md#exchanges).
Twelve alternating pairs measured 1,162 → 1,157.5 ns synchronous
and 6 → 6 ns batched, medians.

Idle M4 Pro, [Jan 1, native G values released without recursion](../iterative-drop.md#testshello).
Bedrock is unchanged. Three boots measured 1,019 ns synchronous and 5 ns
batched, medians.

M5 Max, [Dec 31, the output of a program whose slot was reused](../kept-logs.md#testshello).
Twelve alternating pairs on a busy Mac measured 1,215 → 1,210.5 ns
synchronous and 6 → 6 ns batched, medians.

M5 Max, [Dec 30, saving all that a named program can start](../saved-programs.md#what-it-costs).
Five alternating pairs on a busy Mac measured 1,141 → 1,145 ns synchronous
and 5 → 6 ns batched, medians.

Graviton4 `m8g.xlarge`, a Nitro Sandbox in direct mode,
[Dec 29, the first hosted run](../hosted-graviton.md#start-ram-and-idle).
Five boots measured 1,754 ns synchronous and 12 ns batched, medians.

M5 Max, [Dec 31, pool frames given back for store records](../store-record-reclaim.md#doorbell-control).
Six alternating pairs on a busy Mac measured 1,221 → 1,232.5 ns synchronous
and 6.5 → 6.5 ns batched, medians.

M5 Max, [Dec 31, channels that Home holds](../home-channels.md#time).
Ten alternating pairs of the G twin `tests.hello` at a load of 81 measured
1,272.5 → 1,277 ns synchronous and 7 → 6.5 ns batched, medians.

M4 Pro, [Dec 29, an installation's key without a Linux service](../installation-grant.md#hello).
Ten alternating pairs on a busy Mac measured 1,315 → 1,294.5 ns synchronous
and 6 → 6 ns batched, medians.

M4 Pro, [Dec 27, a machine stack for each coroutine's function](../coroutine-machine-stacks.md#scheduling).
Eight alternating pairs without CI measured 1,185.5 → 1,184 ns synchronous
and 6 → 6 ns batched, medians.

M4 Pro, [Dec 27, stacks charged for their page tables](../stack-page-tables.md#testshello-and-the-first-mib-of-a-stack).
Eight alternating pairs measured 1,196 → 1,206 ns synchronous and
6 → 6 ns batched, medians.

M5 Max, [Dec 27, second Pi profile](../pi5-foundation-trial.md#control-and-procedure).
One headless pair measured 1,563 → 1,252 ns synchronous and 9 → 7 ns batched.

M5 Max, [Dec 27, Pi startup recovery](../pi5-touch-recovery.md#host-control).
One headless VM pair measured 1,545 → 1,563 ns synchronous and 8 → 9 ns batched.

M5 Max, [Dec 29, turns in a busy native cell](../native-turns.md).
Twenty alternating pairs measured 1,102 → 1,099 ns synchronous and
5 → 5 ns batched, medians.

M5 Max, [Dec 26, editable Pi boot](../pi5-editable-boot.md#host-control).
One headless VM run per version measured 1,432 → 1,577 ns synchronous
and 7 → 10 ns batched.

M4 Pro, [Dec 27, warm pages in both halves of a stack](../held-stack-reuse.md#single-values).
Six alternating pairs measured 1,080.5 → 1,081.5 ns synchronous and
5 → 5 ns batched, medians.

M4 Pro, [Dec 27, stacks claimed by live values](../live-data-stacks.md#loops).
Eight alternating pairs on an idle Mac measured 1,028 → 1,026.5 ns
synchronous and 5 → 5 ns batched, medians.

M5 Max, [Dec 26, input discovery](../pi5-input-discovery.md#host-control).
Headless, one run before and two after measured 1,810 → 1,616–1,652 ns
synchronous and 9 → 8–10 ns batched.

M5 Max, [Dec 25, local service teardown](../pi5-warm-restart.md#host-control).
One busy host pair measured 1,931 → 1,334 ns synchronous and 10 → 7 ns batched.

M5 Max, [Dec 25, a virtual clock behind `sim=`](../sim-clock.md). Eight
alternating pairs of a boot without the word. Synchronous 1,045 → 1,032 ns
and batched 5 → 5 ns, medians.

M4 Pro, [Dec 25, native pulls control](../native-pulls.md).
Four alternating headless pairs measured 1,079 → 1,073 ns synchronous and
5 → 5 ns batched.

M5 Max, [Dec 22, pointer source](../pi5-alphabet.md#host-control).
One headless VM pair measured 1,020 → 1,015 ns synchronous and
5 → 5 ns batched.

M4 Pro, [Dec 25, channel limit](../channel-limit.md). Four alternating
pairs of the G twin `tests.hello` measured 1,024.5 → 1,024 ns synchronous
and 5 → 5 ns batched.

M5 Max, [Dec 22, native Dawn transport](../pi5-native-dawn.md#host-controls).
One headless VM pair measured 1,144 → 1,229 ns synchronous and 6 → 7 ns
batched. The after run overlapped the cross-build. A final control
after removing the temporary scheduler trial measured 1,097 and 5 ns.

M5 Max, [Dec 22, Pi touch input control](../pi5-rail.md#input-and-hello-control).
One headless VM pair measured 1,098 → 1,019 ns synchronous and
5 → 5 ns batched.

M5 Max, [Dec 22 local GPU ring control](../pi5-gpu-hello.md). One
Mac VM pair measured 1,106 → 1,134 ns synchronous and 5 → 5 ns batched.

Raspberry Pi 5, [Dec 25, a virtual clock behind `sim=`](../sim-clock-pi5.md).
Eight alternating pairs in one boot without the word. Synchronous
3,000 → 3,065 ns and batched 21 → 21 ns, medians.

Raspberry Pi 5, one native boot with a RAM store. One synchronous round
trip took 2,979 ns on average and a batched operation took 21 ns.

- [Dec 21, native Pi 5 boot](../pi5-hello.md)

M4 Pro, six alternating pairs without CI. Synchronous 1,060 → 1,054 ns
and batched 5 → 5 ns per operation, medians.

- [Dec 18, fork diagnostics](../fork-delay.md#doorbell-control)

The [scene compatibility checks](../scene-compatibility.md#hello-control)
used an unchanged image under concurrent builds. The smoke boots
measured 1,331 → 4,674 ns synchronous and 7 → 16 ns batched
around the final pairing and replacement series.

The M5 Max scene experiment used the same Bedrock image. Single smoke
boots measured 1,194 → 1,192 ns synchronous and 5 → 5 ns batched.

On the loaded M5 Max, three alternating raw admission pairs measured
1,316 → 1,546 ns synchronous and 8 → 7 ns batched, medians.

- [Dec 18, K4 raw admission](../kvr-admission.md#hello)
- [Dec 18, scene ink control](../scene-ink.md#submission-and-frames)
- [Dec 18, waiting threads](../space-turns.md#doorbell-control)
- [Dec 18, large objects](../space-recount.md#doorbell-control)
- [Dec 17, boot publication removal](../boot-publication-removal.md)

The native select change leaves this C control unchanged. M5 Max smoke
boots under varying VM load measured 1,502 → 5,451 and 2,219 ns synchronous
and 8 → 7 and 10 ns batched.

- [Dec 18, native select](../native-select.md#hello-control)

On the M5 Max with live Cell inspection, medians over three pairs were
1,745 → 1,710 ns synchronous and 9 → 9 ns batched under high host load.

- [Dec 18, live Cell inspection](../live-cells.md#hello-control)

[Dec 18, watched START](../launch-completion.md#hello-control) on the
M5 Max with other builds active. The baseline measured 5,062 ns
synchronous and 8 ns batched. Two subsequent smoke boots measured
2,867 and 1,703 ns synchronous, 14 and 9 ns batched.

M5 Max, [Pi event polling control](../pi5-native-dawn.md#ring-review-control).
One headless pair measured 1,228 → 1,109 ns synchronous and 6 → 5 ns batched.
