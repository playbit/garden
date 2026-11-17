# 2026-11-17, vzrun ends a guest whose sv does not come up: how often a boot prints nothing, and when sv's first ask comes

`vzrun` ends a run whose `sv` has not asked the time port ten seconds
after the VM started (docs/vzrun.md 8). Nothing on the ring, the
doorbell or the exit path changed. The usual machine, shared with other
sessions, whose builds held its load average between 3 and 200 through
the sitting. Every boot is the shipped form, `vzrun <Image>
<initramfs.cpio> "console=hvc0 thp_anon=2M:always
driver_async_probe=virtio-pci srcutree.convert_to_big=1 --
/tests/counter.bin" 2048 4 disk=<image>`, on a sparse 16 GiB image made
for it with `mkfile -n 16g` and deleted after, its input `/dev/null` and
its output a file; the loops ran the Garden image of main ecf681e0, built
before this change.

## The boot that prints nothing

The boot whose whole output is `vzrun`'s line about its 120 s, which is
what a `vzrun` without the check says of it:

| Boots, one after another | boots | printed nothing |
|---|---|---|
| one loop | 500 | 0 |
| two loops side by side | 1,000 | 1 |
| one loop, `initcall_debug ignore_loglevel` on the line, so that the kernel prints through the probes | 60 | 0 |

The one was at 11:21:06, the Mac's load average then 112.8, of which the
two loops are about 3. In the Mac's unified log, which has the VMs of
every session, 4,242 VMs were started from midnight to 11:44:30 and
three have the console device's line, `VirtioConsoleDevice: Cannot
transmit data for closed port id 0.`, at 10:12:38, 11:19:43 and
11:21:06. Each of the three lived until its `vzrun`'s 120 s and ran no
cell. Thirteen more ran no cell, and each of those was over within ten
seconds. A VM is counted by the lines the hypervisor writes when its
vCPUs are made (`NestedRestrictedRegister`, `Input = 0x0`), and a cell
by the lines with the inputs that `sv`'s first `KVM_RUN` brings.

The stalled VM's process, sampled for three seconds eleven seconds in:
two vCPU threads in the guest for more than 99% of the samples with no
interrupt acknowledged, one in the guest for 98% with timer interrupts
taken, and one idle but for its ticks; no other thread of the process
busy. That fits a console write that spins for its buffer with
interrupts off, a `printk` that spins for the console, and a CPU that
waits for one of the two; which CPU does which was not read out of the
guest.

So one boot in about 1,400 on a day when the Mac was busy, and none in
500 from one loop: too few to say what the rate is on an idle Mac, or
that the load is the cause and not only the company.

## sv's first ask

From the completion of the VM's start to `sv`'s first ask on the time
port, by a `vzrun` patched to print it, twelve boots each:

| The Mac's load average at the start | ms, the range | median |
|---|---|---|
| 50, a build of Garden running beside | 163 to 385 | 232 |
| 200, and falling | 89 to 347 | 100 |

Ten seconds is 26 times the longest. A guest whose init only waits, in
place of `sv`, was ended 11.4 s after `vzrun` was run, the load average
189, and 10.7 s after with `agent=` on the line, where main's `vzrun`
had it running still after 25 s, when it was killed; each with status 3
and the line of docs/vzrun.md 8.

Not measured: the ask on an idle Mac; a run with a window, where the VM
starts when the window is fullscreen; `Garden.app` by itself, whose
failure is an alert; the Pi, which has no `vzrun`. Why the framework has
the port closed is not known. What is said of its code here and in
docs/vzrun.md 8 is by the disassembly of the VM service,
`com.apple.Virtualization.VirtualMachine` 308.2.7 of macOS 27.2, read
once and against no other version: the transmit path of its console
device writes the line for a port that is not open, returns without
marking the buffer used and stops reading the queue; port 0 of a console
without the multiport feature is opened when the driver sets
`DRIVER_OK`; and every port is closed by a device reset and by a job it
runs later on the device's queue. Which of those closed the port in
these boots was not found.
