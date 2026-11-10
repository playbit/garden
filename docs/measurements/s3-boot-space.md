# 2026-11-10, S3, the boot space, restart and the way back

docs/source_plan.md S3: an instance with no image on its line boots a
root out of the boot space, `HALT` with `SYS_HALT_RESTART` has `sv`
execute itself instead of powering off, and a root that does not come up
is left for good (docs/source.md 9, docs/store.md "The boot space").
Nothing on the ring, the doorbell or the exit path changed; `HALT` reads
one more register, and a boot gains the choice of a slot. Apple M5 Max,
macOS 27.2, the Garden image (Linux 7.3.3) nested under
Virtualization.framework, 4 KiB host pages, the memory display.

`apps/hello`, `main` and this change built in two checkouts and run turn
and turn about on a clone of the store (`incognito=1`), in three sets.
Every run made 1,001,035 exits and 32 to 36 ns per batched op.

| Set | `main`, ns per round trip | This change |
|---|---|---|
| `main` at 48230ba, `main` first in each pair | 31,693 / 31,757 / 30,648 | 32,986 / 33,565 / 31,120 |
| `main` at 512580a, this change first | 30,629 / 30,408 / 30,367 | 31,107 / 31,470 / 29,999 |
| the same, six rounds, the order rotated | 31,015 / 30,368 / 31,982 / 30,861 / 30,869 / 29,636 | 31,401 / 30,424 / 31,737 / 30,645 / 31,402 / 29,965 |

The first two sets read this change higher in five pairs of six, by 0.5
to 1.8 µs. The one thing it adds to a test run's `sv` is 2 MiB of static
buffer for a slot, which moves `sv_cells` by that much in the binary and
is never touched, so the third set ran a third build beside the two,
this change with the buffer at 16 bytes: 30,858 / 30,573 / 30,447 /
31,418 / 30,849 / 29,157. Its means are 30,788 for `main`, 30,929 for
this change and 30,550 without the buffer, inside a spread of about
2 µs that each of the three has by itself: none that the buffer
explains. An independent review was reading files on the machine during
the second and third sets.

Six more pairs after the three rebases that followed, the order `main`,
this, this, `main` in each: on `main` at f73f42c 30,645 and 31,501
against 30,767 and 31,019; at e2fa9a4 31,155 and 30,706 against 32,602
and 33,116; at a006ce9 29,366 and 29,366 against 29,281 and 29,479.
Over all eighteen pairs this change reads 0.51 µs (1.7%) higher in the
mean, from 0.5 lower to 2.4 higher. Other sessions built and measured on
the machine through the day, which was not watched for; the last two
pairs, the lowest readings of the day on both sides, are level. Nothing
of the change runs on a round trip and the exits are the same to the
last one. What these runs leave open is a cost under half a microsecond
from where `sv`'s tables now lie, which neither the third set nor the
last pairs show.

A boot, from `garden boot` to the gateway's first pong, each on a fresh
VM:

| Boot | ms |
|---|---|
| a line of images, the compositor and the gateway | 279 / 295 / 297 / 301 / 314 |
| the boot space, the same two from the image cache | 281 / 288 / 289 / 298 / 299 / 299 / 302 / 303 |
| `garden try`: a clone of the store and the trial slot by `system=` | 259 / 267 / 286 / 329 |

A boot of the boot space reads and checks two slots, good to see whether
current is on trial and then current: 4 MiB read and 560 KiB hashed,
which the table does not show against a boot from a line.

An activation, timed from the Mac by a script that sends `ACTIVATE` and
then a ping every 5 ms, four in a row on one VM, the root's `sv` the one
running: init's `DONE`, after it wrote current and committed with
`SYNC`, at 21, 28 and 45 ms (one was lost with the restart); the
restarted gateway's first pong at 65, 68, 84 and 90 ms. Pings sent in
the first 25 to 47 ms got no answer; every later one did. `garden
activate` itself reports 626 to 648 ms, of which 500 is its wait for the
answer to a first ping that falls in that window. `garden stage`, the
pushes of images the cache holds included, 14 to 24 ms.

The trial before the step, a patch not in the tree that made `sv`
execute `/init` where it would power off, measured the parts: from the
decision to the next life's first line 28 to 39 ms, to the compositor's
first frame 72 to 84 ms. Not measured in the built step: the `execve`
by itself, an activation into a root that names another `sv` (two
executions; `garden activate` reports 631 to 634 ms for it, under the
same 500), `display=1`, and the Pi.
