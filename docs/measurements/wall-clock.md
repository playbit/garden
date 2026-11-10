# 2026-11-10, the wall clock from the host

docs/time.md: the wall clock is the kernel's `CLOCK_REALTIME`, which `sv`
steps to `vzrun`'s answers on the time port, where it was `time=<ms>` on
the kernel's line plus the monotonic clock since `sv` read it.
`SYS_OP_TIME` reads one argument more and its handler one other clock;
nothing on the ring, the doorbell or the exit path changed. Apple M5 Max,
macOS 27.2, the Garden image (Linux 7.3.3) nested under
Virtualization.framework, 4 KiB host pages, the memory display.

How a cell's clock was compared with the Mac's: `apps/time`, which prints
`SYS_OP_TIME` once a second, twelve times, with each console line
stamped by the Mac's clock as a script on `vzrun`'s output read it; before
the change an app not in the tree that printed the op's result twenty
times the same way. The difference includes the console's own delay,
about a millisecond, before and after.

| The Mac's clock minus the cell's | Before | After |
|---|---|---|
| from the first read, every line of a run | 243.3 to 243.4 ms; 254.6 to 254.8 ms in a second boot | 0.9 to 1.7 ms |
| after the VM was paused for 5.25 s | 5,505.0 to 5,505.1 ms, and so on for good | 0.9 to 1.4 ms: `sv` stepped +5,249.989 ms within the second |
| the same beside four `apps/hello` | not run | 1.2 to 1.9 ms: stepped +5,249.197 ms |

Before, the clock was behind by the VM's boot, which `time=` did not
cover, and by every stop of the VM since. The pause is `vzrun`'s
`pause=5`, `vm.pause()` three seconds in, and before the change a patch
that did the same. A sleep of the Mac was tried once, after the change
(below). The machine had slept 33,608 s in the 327 hours awake since its
boot.

| The time port | |
|---|---|
| an ask to its answer, at boot, twelve boots | 204 to 369 µs |
| the same in an idle instance, each minute, from an `sv` patched to print every answer | 142 to 501 µs |
| the same beside four `apps/hello`, after the pause | 285 µs |
| the clock's error after a step | at most half of that |
| the step each minute, that instance, five minutes | +0.529, +0.531, +0.417, +0.565, +0.463 ms: the guest's counter 7 to 9 parts in a million slow against the Mac's clock |
| the Mac's own correction of its clock against that counter (`ntp_adjtime`) | +6.64 parts in a million, 0.57 s a day |

What the port costs a boot. The console device that carries it is a
virtio device more for a run that had none of the other ports (a plain
`./run.sh <image>`); a run with a window, the agent, the peer or the GPU
port had the device already. The kernel's `Run /init` line, eight boots
each, turn and turn about, the same kernel and `vzrun` with the device
left out by an environment variable for the comparison:

| Boot to `Run /init` | ms |
|---|---|
| without the console device | 47.5 / 51.5 / 52.9 / 55.2 / 55.4 / 58.9 / 59.7 / 63.3, mean 55.5 |
| with it | 56.9 / 61.0 / 63.0 / 64.2 / 68.1 / 68.4 / 76.9 / 80.2, mean 67.3 |

About 12 ms, more than the 8.5 ms of M2 step 1 for a device. `sv`'s wait
for the first answer is the round trip above on top. One console device
for the terminal and the ports together would take it back and a
device's worth from every boot with a window; not tried.

The alternative, a real-time clock driver. Virtualization.framework
gives the guest a PL031 at 0x20050000. `CONFIG_ARM_AMBA`,
`CONFIG_RTC_CLASS`, `CONFIG_RTC_HCTOSYS` and `CONFIG_RTC_DRV_PL031` on
top of linux/garden.config: the driver's three lines span 0.09 ms of the
kernel's log, the clock is set 46.7 ms into the boot, the `Image` is the
same 4,782,088 bytes. It reads whole seconds: the cell's clock was 498
ms ahead of the Mac's in the one boot measured. Not kept (docs/time.md
8, decision 2).

`apps/hello`, one cell, on a clone of the store:

| | sync, ns per round trip | batched, ns per op | exits |
|---|---|---|---|
| before | 34,320 | 35 | 1,001,035 |
| after | 32,207 / 33,451 | 36 / 40 | 1,001,035 |

The same exits to the last one; the difference is the machine's, on
which other sessions ran through the hour.

A restart of `sv` (`garden activate` of a root with this `sv`): the next
life asked again and printed its line, round trip 317 µs; the kernel's
clock went through the `execve`, where the old `time=` was written
again for the next life. With a window (`garden boot background=1`):
round trip 209 µs. `vzrun` without a window, which now runs the main run
loop: 0.0% of a core after four idle minutes.

A sleep of the Mac, once, by its owner: an idle instance (`garden boot
incognito=1 offscreen=1`, the compositor and the gateway) booted at
13:57:10, the lid closed at 13:59:53. The Mac's power log (`pmset -g
log`) has it asleep in pieces, 13:59:53 to :56, 14:00:05 to :13, :22 to
:29 and :42 to :46, in dark wake between them, and fully awake at
14:00:40 and from 14:00:46 on.

| | |
|---|---|
| `sv`'s lines, read at 14:00:58 | `stepped +6080.716 ms, round trip 852 us`, then `stepped +3782.757 ms, round trip 221 us` |
| what the guest's counter lost in all | 9.86 s of the 53 s the lid was closed |
| a cell's clock at 14:01:12 (`garden load` of `apps/time`) | between two readings of the Mac's clock taken 53 ms apart, before and after the load |
| a step of 10 ms or more in the minute after | none |
| the port found closed, or an ask not taken | never |
| a ping to the gateway after the wake | 179 µs |

The minute's timer counts time awake and can have fired once between
the lid's closing and the read, so at least one of the two steps was
asked for by a notification. Which of the wake's and the clock's it was,
and when each step came, the console does not say: `sv`'s lines carry
no time.

Not measured: a sleep of hours, a change of the Mac's clock or zone
under a running instance (`TZ=Asia/Kolkata` and `TZ=Europe/Stockholm`
in `vzrun`'s environment gave `+05:30` and `+01:00`), and the Pi.
