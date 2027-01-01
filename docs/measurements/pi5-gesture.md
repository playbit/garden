# 2026-12-30, Pi 5 recovery during startup

G4 standalone recovery and M7 item 10. Same physical 8 GiB Raspberry Pi 5,
Active Cooler, microSD, Touch Display 2 at 1280 × 720, V3D GLES, Linux
7.3.10 with 4 KiB pages and native EL0 cells as the
[protected startup runs](pi5-protected-home.md#installation). No nesting.
M5 Max MacBook Pro, macOS 27.2, 16 KiB host pages. No EEPROM changes.

## Unattended startup

Use the [protected restart procedure](pi5-protected-home.md#timing-method)
and the two control runs from that experiment. The later pair used the
same ad1ee0039 base with the first version of the gesture change. Prepare
a fresh shared test volume with a confirmed Home on B for each build.
The different Bedrock binaries give different desktop bindings. Run the
same Home source and leave the screen untouched. Use UART timestamps
relative to the Pi OS restart line, in ms. The touch column measures the
interval from the multitouch device line to the selected root line.

| Image | Touch to selection | First KMS frame | Second | B rearmed | Alt-Space response |
|---|---:|---:|---:|---:|---:|
| Original | 112 | 10670 | 10786 | 10796 | 10886 |
| Original | 109 | 10691 | 10808 | 10817 | 10890 |
| Gesture | 55 | 10564 | 10666 | 10701 | 11050 |
| Gesture | 40 | 10631 | 10746 | 10770 | 11080 |

The confirmed path no longer sleeps for 70 ms. Both selector trials
rearmed B with the watchdog active. The UI tree showed Skyview and
returned to Home after Escape. The second frame to shortcut response
took 334–384 ms on the new runs versus 82–100 ms before. This includes
the Mac starting the USB keyboard script. The runs do not isolate that
delay or establish faster interaction. These are warm restarts. The
[10.771 s cold result](pi5-protected-home.md#physical-cold-start)
predates the gesture change.

## Physical touch

On the same isolated pair, use a one-shot boot directly into A. Wait
for the logo, touch both upper corners together, lift and tap one row.
The probe timestamps below start at the first fb0 line, after the
logo modeset. They include the person's reaction time.

| Choice | Touch enumerated | Chord recognized | Menu drawn | Choice accepted |
|---|---:|---:|---:|---:|
| Previous desktop | 157 ms | 699 ms | 1,195 ms | 2,780 ms |
| Raspberry Pi OS | 157 ms | 593 ms | 788 ms | 2,161 ms |

On A the new desktop was already starting. The chord restarted Bedrock
and the menu handed the request to the confirmed owner on root
`ec5cc2bb7630`. Init installed the previous selection. The probe recorded
root `8007edddffec`, binding `304eb76db7d4`, attempt one and confirmation
after the first KMS frame. The title was back at y=8. In the source
editor `sys.home.frame.BAR` still read 32, the value from the later edit.

The second run started that recovered desktop. The gesture again
restarted Bedrock. The probe recorded `operator: start Pi OS` and SSH
reached Pi OS `6.18.39+rpt-rpi-2712` with marker 71. Both runs used real
touch input on a fresh Linux boot from Pi OS. Neither used the
[long diagnostic wait](pi5-protected-home.md#touch-recovery-on-the-glass).

## Timeout and lost input

After the glass runs, allow one corner to be down at the slot snapshot
and arm the listener even when device discovery finishes late. Cancel
detection on a lost report. In a separate diagnostic image replay only
the two corner reports in Bedrock during startup on protected B. Leave
the menu untouched. The probe recorded 10.108 s from menu to continue,
the same confirmed binding `fd0a6c440ce7` on both sides, then two frames
and selector confirmation at 21.955 s from the Pi OS restart line.
That run exercises the timeout and watchdog. It does not measure
ordinary boot latency. The replay code is absent from the normal image.

A local ASan and UBSan replay of the contact and menu routines covered
a split chord, expiry, the presentation marker, an early tap, incomplete
release, row crossing, an extra finger and a dropped report. Only a
fresh press and release in a single row selected a recovery action.

## Hello

On the M5 Max, one Garden VM run of the C hello before and after the
change on f14842939 gave 1,152 and 1,332 ns per synchronous NOP,
5 and 7 ns batched. Both printed the greeting and all cells exited.
These are smoke tests under variable host load. The Mac VM does not
enter the installed Pi's gesture handler.
