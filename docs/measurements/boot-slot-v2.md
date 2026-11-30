# 2026-11-13, boot slot version 2, a root's boot and restart

The boot space's slot version 2 (docs/store.md, "The boot space") moves
the reading of a root's line from `sv` to init: on a boot from the boot
space `sv`'s `WORDS` names the slot alone, and init maps the boot space
at its start and reads the line there, where it mapped the space only
at its first `STAGE`, `ACTIVATE`, `GOOD`, `ROOTS` or `COLLECT` before.
That is the one change on the boot path: one more mapping and one more
first access of a block, read from the drive and verified, before init
starts the roles.
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), offscreen
memory display.

## Method

Two store images, each with a root of a compositor and a gateway from
the image cache, current and declared good: one staged and activated by
`main` at 4b3a6ff (`sv`, init, the images and `garden` of that build, a
slot of version 1), one by this change (version 2). Eight pairs, the
order alternating, each side its own initramfs:

- `garden boot -n <store> offscreen=1` with no image, to the gateway's
  first pong, as `garden boot` reports it;
- twice, a probe on the agent socket: `ACTIVATE` of the current root,
  then a `PING` every 5 ms, timing init's `DONE` and the first `PONG`
  after 15 ms or more without one, which is the restarted gateway's;
- `garden halt`, and `sv`'s pool line for the life after the last
  restart: its first accesses and their mean under the lock.

Then, on this change, the same boot with an init that read the counter
before its map of the boot space and after it parsed the line, and
printed the difference, at six restarts in a row (not in the tree).

## Results

| | `main` | this change |
|---|---|---|
| boot to the gateway's pong, 8 boots | 259 to 283 ms, mean 268.6 | 251 to 279 ms, mean 268.0 |
| `ACTIVATE` to init's `DONE`, 15 restarts | 57.0 to 76.8 ms, median 68.9 | 57.5 to 78.7 ms, median 63.7 |
| `ACTIVATE` to the restarted gateway's pong, 15 restarts | 102.7 to 133.9 ms, median 114.3, mean 115.3 | 102.5 to 122.2 ms, median 113.9, mean 113.2 |
| first accesses in a restarted life, 8 halts | 4 every time | 5 every time |
| init's map of the boot space and its read of the line | none | 420 to 532 µs, 6 restarts |

Sixteen probes ran on each side; one on each lost init's `DONE` in the
restart, as docs/measurements/s3-boot-space.md saw once, and is left
out.

## What it means

The boot and the restart are the same on both sides within their
spread, 25 ms for a boot and 30 ms for a restart, which the 5 ms between
pings coarsens further. What this change adds is what the pool line
counts, one first access in every life booted from the boot space, and
what the counter in init measured, about half a millisecond for the
mapping of the three slots' window and the first access of the booted
slot's block, against a restart of about 114 ms. A first access of a
block read from the drive is 179 to 195 µs by
docs/measurements/store-v3.md; this one was not timed apart from the
mapping.

Not measured: a boot with a window, a restart into another `sv` (two
executions), and the Pi.
