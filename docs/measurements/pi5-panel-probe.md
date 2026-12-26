# 2026-12-26, Pi 5 touchscreen startup

These trials used the #825 tree with the native encoder limit raised
for Home, before the new Home in #812 and the compiler fix in #832.

M7, time to first presentation. Raspberry Pi 5, 8 GiB, Active Cooler,
Touch Display 2 on DSI1, SD, native Linux 7.3.10-garden-pi5, 4 KiB
pages, no nesting. MacBook Pro M5 Max, macOS 27.2, 16 KiB pages,
one Debug Probe reader at 115200 baud. Use the [blend startup
procedure](pi5-blend-startup.md) and the same traced initramfs and
private installed store on both boots. Change only the kernel build.
Both use the 4 ms Goodix motion poll request. The startup ID test is
independent of that setting.

One reboot from Raspberry Pi OS per kernel. Both hit the initial
I2C error at 11-005d. Times in seconds from the host timestamp of
the restart message. The initial failure interval starts at the
first failed read and ends at the probe failure message.

| Marker | 25 reads | Driver default, 2 reads |
|---|---:|---:|
| Booting Linux | 7.105 | 7.148 |
| First failed ID read | 7.731 | 7.781 |
| Probe failed | 8.406 | 7.834 |
| Bedrock display | 8.645 | 8.101 |
| Bedrock requests reprobe | 8.819 | 8.273 |
| Goodix multitouch device | 8.852 | 8.306 |
| Home log | 9.546 | 8.776 |
| First KMS flip | 10.578 | 9.983 |
| Second KMS flip | 10.700 | 10.105 |

The failed read interval fell from 675 to 53 ms. Linux to display
fell from 1.540 to 0.953 s. The first failed probe caused no useful
work during the extra retries on this boot. On both boots the existing
post-display probe registered touch 33 ms after the request. Home,
Skyview and returned Home PNGs matched byte for byte. Input to
change views came over paired Ethernet. The registered input device
does not establish that a finger on the glass delivered events.
These are reboot measurements. A first flip can be a clear.
