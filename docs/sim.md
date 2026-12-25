# Deterministic simulation

`tools/sim.py` runs a scenario in a simulated machine whose clock moves only
from one event to the next. The same scenario, seed and build give the same
events in every run. A run can stop at an event or a time, be looked at, go
on, and be replayed from its trace.

```sh
python3 tools/sim.py run tests/sim/storage_power_loss.sim
```

| To | Run |
|---|---|
| choose the seed | `tools/sim.py run <scenario> --seed 12` |
| compare fresh processes | `tools/sim.py run <scenario> --repeat 3` |
| stop and look | `tools/sim.py run <scenario> --stop event:62`, or `--stop time:1090ms`, then `state`, `step`, `run +5ms`, `events 20`, `continue` |
| do that without a terminal | add `--then "state; step 2; state"` |
| replay | `tools/sim.py replay _build/sim/<name>-<seed>.trace`, which takes `--stop` too |

`run` ends with status 0 when the scenario passes, 1 when it fails and 2 when
it cannot run. `replay` ends with 0 when every record is the recorded one,
the recorded failure among them, and 3 at the first that differs. It prints
that record as expected and as it is, after the records before it.

## Scenarios

A scenario is a text file whose first line is `garden-sim 1`. `#` starts a
comment. The settings come first: `world`, `seed`, and `limit`, the most
events one `run` or `until` may take, 10,000 without it. The steps follow,
in order:

| Step | What it does |
|---|---|
| `do <order>` | queues an order to the world, below |
| `run <mark>+<duration>`, `run +<duration>` | lets time pass up to and with that nanosecond. Durations are whole `ns`, `us`, `ms` or `s` |
| `run idle` | runs until nothing is left to happen |
| `until "<text>"` | runs to the first event that contains the text |
| `step [n]` | runs one event, or n |
| `mark <name>` | names the present time. `start` is the first moment |
| `expect <key> <op> <value>` | compares a value of the world's `state`. `$key` is another value of it. `~ <value> <tolerance>` is near |
| `expect event "<text>"`, `expect no event "<text>"` | looks at the events since the last mark |

Seeds, times and limits are integers. A run that reaches its limit fails as a
runaway. A world that says nothing for a minute of the host's time fails as
stalled. Both print the last events.

## Traces

Every run writes `_build/sim/<name>-<seed>.trace`: the version, the scenario
with its hash and its text, the seed, the commit, the SHA-256 of each fixture,
the replay command and the result, then the records. An `event` line has a
number, the time in nanoseconds and what happened. A `see` line is a value the
scenario looked at. A replay on another build says so and compares all the same,
which is how a fix shows the first event it changes.

## Storage

`world storage` is [the object store](../lib/ostore.c) and
[Bedrock's device loops](../bedrock/store_device.c), as they ship, over a drive
of 256 MiB in one process's memory
([tests/sim/storage.c](../tests/sim/storage.c)). It opens no file and no device.

The drive has two states. A write changes what a read sees. A sync that
succeeds makes every write so far durable. When power is lost each 512-byte
sector written since is kept or lost by the seed, so a page can be torn.
A sector written twice since the last sync keeps its last contents or what was
durable, never the first of the two. Each operation takes a base time and up to
as much again by the seed.

| Order | What it does |
|---|---|
| `boot` | opens the store, formatting an empty drive, and checks it against what was committed |
| `create <name>` | makes an object of one block |
| `commit <name> <pages>` | a transaction that writes that many pages, chosen by the seed |
| `flush` | makes the transactions durable. Its end is the acknowledgement |
| `check` | reads everything back and runs `ostore_verify` |
| `power-cut` | the power is lost between operations |
| `fault <read\|write\|sync> <n> <action>` | arms a fault for the nth operation of that kind, or with `+n` the nth from here |

The actions are `eio`, `eintr`, `short` (part of the bytes), `power-before`,
`power-after`, and for a sync `lie`: the drive says yes and keeps nothing.

An interrupted or short operation is taken again. Any other error ends Bedrock,
and with it the machine's power. A boot must find the generation last
acknowledged or the one whose flush was in flight, with the contents it was
committed with ([Writing](store.md#writing)).
`storage_lying_drive.sim` breaks that on purpose:

```text
sim: tests/sim/storage_lying_drive.sim, seed 3: failed at line 21: recovered generation 2, acknowledged 3, in flight 3
```

This world has no cells, so a cell's `COMMIT` and `SYNC` completions and the
flush thread are outside it.
