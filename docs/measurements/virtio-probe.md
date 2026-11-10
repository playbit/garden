# 2026-11-10, the virtio devices probed side by side

`driver_async_probe=virtio-pci` on the kernel's line, which `run.sh` and
`garden boot` now write: the kernel probes the virtio devices at once
where it probed them one after another. Nothing on the ring, the doorbell
or the exit path changed. Apple M5 Max, macOS 27.2, the Garden image
(Linux 7.3.3) nested under Virtualization.framework, 4 KiB host pages,
every boot on a clone of the store, other sessions at work on the
machine.

Where the boot went. The kernel's log of one boot with four devices (the
store, the share, the entropy device, one console device), from each
`virtio-pci ...: enabling device` line to the next:

| Device | ms |
|---|---|
| the store (virtio-blk) | 4.7 |
| the share (virtio-fs) | 12.2 |
| the entropy device | 11.7 |
| a console device | 13.8 |

42 of the 55 ms before init, each device waiting for the one before.

The kernel's `Run /init` line, `_build/apps/wait.bin` on the memory
display, turn and turn about, one build, the word left out of the line
by hand for the comparison:

| Boot to `Run /init` | eight boots, ms | twenty boots |
|---|---|---|
| one after another | 56.6 / 60.3 / 63.9 / 64.3 / 64.5 / 68.4 / 68.5 / 68.6, mean 64.4 | 56.6 to 73.0, mean 66.1 |
| side by side | 23.0 / 23.3 / 23.5 / 27.5 / 27.6 / 27.6 / 27.6 / 27.9, mean 26.0 | 22.5 to 27.9, mean 25.2 |

Through `./run.sh incognito=1 _build/apps/wait.bin`, twenty boots after:
23.6 to 28.7 ms, mean 25.7. Eight boots of main before the change, an
hour earlier: 63.4 to 78.0, mean 71.4.

With a window, the agent port and the desktop (`garden boot background=1
incognito=1 compositor=0 gateway=1 _build/apps/compositor.bin
_build/apps/gateway.bin`), main and then the change, not interleaved:

| | before, eight boots | after, twenty boots |
|---|---|---|
| boot to `Run /init`, ms | 66.3 to 82.6, mean 77.2 | 23.9 to 31.3, mean 27.0 |
| `garden boot` to the gateway's pong, ms | 348 to 475, mean 408 | 313 to 391, mean 353 |

When the cells are made, on `sv`'s monotonic clock, from an `sv` patched
to print it, `wait.bin`, turn and turn about:

| ms | one after another, twenty boots | side by side, eight boots |
|---|---|---|
| `sv`'s first instruction | 53.5 to 70.0, mean 62.5 | 19.9 to 28.2, mean 23.0 |
| every cell made | 62.5 to 81.4, mean 72.3 | 30.7 to 40.5, mean 35.1 |

The console. The kernel opens `/dev/console` for init before it waits
for the asynchronous probes, so init starts without one though hvc0 is
up by then: an `sv` that does not open its own printed nothing and the
kernel panicked on 20 of 20 boots with the word. With `console_open`
(sv/main.c), every line of `sv` and the cell arrived on 20 of 20 boots
without the word, 40 of 40 with it and 20 of 20 with a window, where
the input, agent and time ports were found on every one. The terminal
has less of the kernel than it had: `Freeing unused kernel memory` and
`Run /init` on 57 of the 60, a line or eight more on the other three,
where it was the last six lines without a window and twelve with one.

One console device for the terminal and the ports, which wall-clock.md
left untried: the terminal as a port with `isConsole` of
the ports' device, and the serial device gone. The port then exists only
after two control messages from the host, about a millisecond after the
probe, and the console device is probed last: no line of `sv` on 0 of 20
boots, the kernel's failed open 139 µs before `hvc0` was enabled in the
one boot whose log printed. With an `sv` that waited for the console
(14 to 161 µs) it ran on 20 of 20, `sv`'s first instruction at a mean of
51.5 ms against 62.5 and the cells made at 61.3 against 72.3, with no
line of the kernel on 18 of the 20. Under the side-by-side probe it adds
nothing, cells made at a mean of 35.4 ms against 35.1 over eight boots
each, and `sv` waited up to 675 µs. Not kept.

`apps/hello`, one cell, on a clone of the store, this `sv`:

| | sync, ns per round trip | batched, ns per op | exits |
|---|---|---|---|
| one after another | 32,926 | 34 | 1,001,035 |
| side by side | 34,584 | 41 | 1,001,035 |

The same exits; the difference is the machine's. A first run one after
another took 51,976 ns per round trip with the same exits: the VM stood
still for ten seconds in it, which `sv` saw as a step of +9,862.694 ms
at its next ask of the time port. What stopped it is not known; it did
not happen again in the two runs above or in any other boot here.

Not measured: the Pi, whose devices are not virtio; a boot with the GPU
port's two devices timed (`gpu=0` with `apps/gpuring` ran); which device
is the slowest now, and whether the boot is shorter without it.
