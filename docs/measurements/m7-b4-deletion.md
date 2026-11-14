# 2026-11-14, M7 B4, the deletion: the kernel without DRM, what the images weigh, and the desktop's boot with a window

docs/m7.md 9, B4: the software renderer, the C compositor, `sv`'s DRM
display, `vzrun`'s virtio-gpu device and the kernel's DRM options are
gone. Nothing of it is on the cell-to-`sv` path; this is the check that
the kernel's new configuration left `tests/hello` where it was, and what
the deletion took off the images.

The usual machine, the Garden image nested under Virtualization.framework,
4 KiB pages, Linux 7.3.3. On 2026-11-13, the two kernels booted turn and turn about,
three rounds, under the same `sv`, initramfs and `vzrun`, the change's:
`tests/hello` alone, without a window, `incognito=1`. The Mac's load
average fell from 5.4 to 2.5 over the six runs, which is the drift down
both columns.

| `tests/hello` | the kernel with `CONFIG_DRM` and virtio-gpu | without |
|---|---|---|
| a synchronous round trip | 31,499 / 30,213 / 29,620 ns | 31,256 / 31,480 / 28,892 ns |
| a batched op | 34 / 32 / 31 ns | 34 / 35 / 31 ns |
| the kernel's `Run /init` | 26.2 / 26.3 / 25.8 ms | 25.3 / 22.6 / 26.2 ms |

No difference that these runs show, in the round trip or in the boot:
without a window no display device was attached before either, so the
kernel had nothing of DRM's to probe. What a window's boot cost with the
device (docs/measurements/m4-step-8-numbers.md, 5 to 18 ms of probing)
is not paid any more, and was not measured again, since the two builds
do not show the same thing in a window.

| What the deletion took off | before | after |
|---|---|---|
| the kernel's image | 4,782,088 bytes | 4,319,240 |
| `sv` | 231,208 bytes | 221,832 |
| the compositor's image, `_build/apps/compositor.g.bin` | 530,744 bytes | 414,968 |

## The desktop's boot with a window

2026-11-14, the change on main as of ec2e8ba (rsms/garden#188), on the
MacBook's own display, the only one online, the Mac untouched: 186 s
since its keyboard or trackpad was last touched before the first boot,
194 s after the last. Twenty boots of the desktop, each halted before
the next, the window behind the application in front, every boot on a
clone of the store, the Mac's load average 3.5 to 5.2:

    _build/garden boot background=1 incognito=1 compositor=0 gateway=1 gpu=2 \
        _build/apps/compositor.g.bin _build/apps/gateway.bin _build/apps/gpu.bin

| | twenty boots |
|---|---|
| `garden boot` to the gateway's pong | 299 to 397 ms, mean 318 |

The first boot was the 397; the nineteen after it were 299 to 333. It
is not a before and an after: docs/measurements/virtio-probe.md has 313
to 391 ms, mean 353, for the desktop of 2026-11-10, the C compositor
and the gateway on the display device, in another sitting. The pong
waits for `vzrun`, the kernel, `sv`, init and the gateway, not for the
compositor's first frame, which in a boot of this build with a window
in front was presented 45.0 ms after the compositor's cell was made.

Not measured: the kernel's boot with a window, with and without the
display device, since the two builds do not show the same thing in
one; fullscreen; an external display.
