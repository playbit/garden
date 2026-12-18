# 2026-12-18, explicit G preparation, time to receive a Program

The [two-editor fixture](explicit-preparation.md) still benefits from
verified local reuse. Even the fastest native rebuild after collection
took longer than the slowest cached restart for the second editor.

Run `gmake` and then `python3 -Bu tests/compiler/preparation.py` twice
at `45c6b3f9`. Each run alternates C and native Source for a fixed C
launcher, then for a fixed native launcher. Each pairing starts with a
fresh store. Both runs completed. The second run also asserted the
launcher path and exact collection count recorded in the first run.

The table shows both observations in **microseconds**, in run order.
Use the second `prepare 0 in` line on each boot. It measures the request
through receipt of the typed Program for the second editor, including
its worker. The first editor's retry can overlap a cancelled request.
On a native miss the timer includes starting both compiler children.
It excludes VM boot, source import, launcher compilation and starting
the editor and its worker.

| Launcher | Editor and worker | Empty cache | Cached restart | After collection | New profile key |
|---|---|---:|---:|---:|---:|
| C | C | 843298, 852329 | 1190, 1164 | 848493, 841548 | 843421, 853524 |
| C | Native | 13566, 13717 | 1301, 1298 | 6367, 6454 | 6427, 6797 |
| Native | C | 855722, 845376 | 1192, 1364 | 847311, 845056 | 846712, 844092 |
| Native | Native | 15785, 11962 | 1275, 1295 | 6674, 6614 | 6329, 6908 |

The second editor required two compiler jobs on boots one, three and
four and zero on boot two. The whole scenario prepared three selections
and ran six, zero, six and six jobs respectively. These samples cover a
small editor and one dependency. The [N7 build measurements](native-qualification.md)
time a different path that includes the host CLI and transport.

Apple M5 Max Mac17,7, macOS 27.2, 16 KiB host pages. Virtualization.framework
with four vCPUs, 2 GiB RAM, 1 GiB store, Linux 7.3.3, 4 KiB guest pages,
EL0 cells and no nesting.
