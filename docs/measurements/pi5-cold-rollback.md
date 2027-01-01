# 2026-12-27, Raspberry Pi 5 shared foundation cold rollback

Dec 27, 2026. G4, physical 8 GiB Pi 5, 4 KiB pages, Touch Display 2,
paired Ethernet and USB KVM, EEPROM 086b83e3, Linux 7.3.10 on the
selector and both foundations. Both booted the same confirmed desktop
root `ca013720cda7` from the shared copy of the B store.

Each line below is one run. Times in seconds from the first UART
`RPi: BOOTSYS` line on the Debug Probe, measured on the Mac with a
monotonic clock. This excludes the initial firmware interval before
that line. USB buffering can group adjacent messages.

| Path | Selector Linux | Selector decision | Garden Linux | First KMS | Second KMS |
|---|---:|---:|---:|---:|---:|
| Physical power cycle after a failed B, retained A | 5.953 | 6.807 | 14.417 | 17.524 | 17.642 |
| Normal restart from Pi OS, preferred B | 5.984 | 10.116 | 10.139 | 13.692 | 13.826 |

[Enable cold protection](../running.md#keep-a-fallback-across-power-loss).
For the negative test, boot a disposable selector once with the same
reset target as the ordinary selector. Replace only the supplemental
`/witness` in the disposable archive with a test PID 1 which requests
a plain reset before executing Bedrock. B's kernel started, then the
reset reached A. Neither foundation's files changed.

After A displayed Home, return to Pi OS, verify the zeroed ticket and
restore the Pi OS tryboot file. Shut down, remove USB-C power and
reconnect. The next boot saw the consumed ticket and reset into A.
The second firmware pass began 7.836 seconds after the first. Return
to Pi OS again, check both original profiles, the archived trial and
the recovery configuration against saved hashes, then run `cold retry`
and reboot normally. B confirmed after its second flip. The paired
bridge reported an active watchdog in each session. Both Home
captures were byte-identical PNGs.

This covers a cold start following a controlled failure. It does not
exercise a power cut during an SD write, firmware failure, a watchdog
timeout, or failure after the display confirmed.
