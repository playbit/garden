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
| stop and look | `tools/sim.py run <scenario> --stop event:62`, or `--stop time:1090ms`, then the commands below |
| do that without a terminal | add `--then "state; step 2; state"` |
| replay | `tools/sim.py replay _build/sim/<name>-<seed>.trace`, which takes `--stop` too |

Where a run is stopped it takes `state`, `see <key>`, `events [n]`, `step [n]`,
`run +5ms`, `tree <name>`, `shot <name>`, `continue` and `quit`. Looking changes
nothing that comes after. A `step` or `run` past the scenario's next order does. A
stop is after a whole instant, or where one failed. `quit`, or the end of `--then`
without `continue`, leaves the run there: the status is 0, whatever would have
followed, and no trace is written.

`run` ends with status 0 when the scenario passes, 1 when it fails and 2 when
it cannot run: a mistake in the scenario or trace, or a machine that does not
start or that refuses its line. An order that is one and does not go when its turn
comes, as a `flush` with the power off, fails the run. With `--repeat` it ends with 3 when two runs differ
in a record or in how they end. `replay` ends with 0 when every record is the recorded one,
the recorded failure among them, and 3 at the first that differs. It prints
that record as expected and as it is, after the records before it.

## Scenarios

A scenario is a text file whose first line is `garden-sim 1`. `#` starts a
comment. The settings come first:

| Setting | What it is |
|---|---|
| `world <name>` | `storage` or `garden`, below |
| `seed <n>` | the seed, unless `--seed` gives another |
| `limit <n>` | the most events one `run` or `until` may take, 10,000 without it |
| `boot <word or binary>...` | the garden world's line |
| `find <key> "<regex>"` | names a value of the scene tree: the pattern's first group where it first matches |
| `unrecorded "<text>"...` | leaves out the printed lines with this text, which say how long the host took |

The steps follow, in order:

| Step | What it does |
|---|---|
| `do <order>` | queues an order to the world, below |
| `run <mark>+<duration>`, `run +<duration>` | lets time pass up to and with that nanosecond. Durations are whole `ns`, `us`, `ms` or `s` |
| `run idle` | runs until nothing is left to happen. The clock stays at the last event |
| `aim <duration>` | runs to the next moment from which a vblank is exactly that far ahead |
| `until "<text>"` | runs to the first event that contains the text |
| `step [n]` | runs one event, or n |
| `mark <name>` | names the present time. `start` is the first moment |
| `expect <key> <op> <value>` | compares a value of the world's `state`, or a `find`. `$key` is another value of it. `~ <value> <tolerance>` is near |
| `expect event "<text>"`, `expect no event "<text>"` | looks at the events since the last mark |
| `tree <name>` | writes the shown frame's scene to `_build/sim/<name>.tree` |
| `shot <name>` | writes the same frame's pixels to `_build/sim/<name>.png` |
| `freeze <duration>` | lets that much of the host's time pass and fails if the state changed, or the scene in a world that has one |

Seeds, times and limits are integers. A run that reaches its limit fails as a
runaway. A world that says nothing for a minute of the host's time fails as
stalled. Both print the last events. A world that stalls or dies before its first
event is a scenario that cannot run, which ends with 2.

## Traces

A run that ends writes `_build/sim/<name>-<seed>.trace`: the version, the scenario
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
| `check` | reads everything back and, unless a commit waits for its flush, runs `ostore_verify` |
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
sim: tests/sim/storage_lying_drive.sim, seed 3: failed at line 23: recovered generation 2, acknowledged 3, in flight 3
```

This world has no cells, so a cell's `COMMIT` and `SYNC` completions and the
flush thread are outside it.

## Garden

`world garden` boots the whole of Garden in a VM with the word `sim=<seed>`.
Bedrock, the cells and the store are the ones that ship. The clock, the
random bytes and the order of the threads are the run's
([bedrock/sim.c](../bedrock/sim.c)). The setting `boot` takes the words and
binaries of a [run.sh](running.md) line:

```text
world garden
seed 1
boot _build/tests/sim_clock.g.bin
```

Each run has a blank store of its own under `_build/`, which is deleted after
it, no window and no network device. Its console is
`_build/sim/<name>-<seed>.console`. A scene tree needs a boot with `gateway=`.
Only a kill the driver cannot catch leaves its VM and store behind.

### How Bedrock runs on virtual time

One thread runs at a time, the one with the turn. A thread gives the turn up
where it would sleep. When none can run, the main thread serves the host's
devices, and when those are quiet the instant is over. Only then does the clock
step to the next event, straight to its time.

```mermaid
sequenceDiagram
  participant T as tools/sim.py
  participant M as Main thread
  participant C as Cells' threads, one at a time
  T->>M: run until 1005 ms, at most 10000 events
  loop the earliest event
    M->>M: clock = its time, apply it
    M->>C: the turn
    C->>C: run until each one waits
    C->>M: nobody can run
    M->>M: descriptors and the GPU are quiet
  end
  M->>T: the events, stop 7 1005000000 time
```

- **Clock.** Monotonic time starts at 1,000,000,000 ns and the wall clock at
  2026-01-01T00:00:00Z. Both stand while cells run, so work takes no time. An
  instant of more than 4,096 steps is the exception: each further step takes a
  microsecond, so that a program that loops until the clock moves goes on, as Home
  does until a motion moves a pixel. A step is what a cell does between two calls to
  Bedrock.
- **Looks.** What the cells do to answer one while a run is stopped takes no time
  at all, so however many there are the clock stays.
- **Order at one time.** Input goes first, since it is given while the clock
  stands. Then a packet's arrival, the vblank, the flush tick, and the cells' deadlines by slot. Each
  is an instant of its own: all it makes runnable runs before the next.
- **Order of the threads.** The seed and the number of the event order them. One
  that runs on goes behind the others every 1024 steps. The GPU's cell is behind
  all others.
- **Random bytes.** A stream for each thread, from the seed. No entropy of the
  machine reaches a cell.

| Event | It says |
|---|---|
| `wake <slot> <binary>` | a cell's deadline came |
| `flush tick <n>` | the store's timer came |
| `present <frame>`, `shown <frame>` | a frame was handed to the display, and the vblank that showed it |
| `input <line>` | the scenario's input |
| `say <slot> <line>` | a line a cell printed |
| `exit <slot> <binary> <code>` | a cell ended, by itself, by a `fault`, or `stopped` |
| `link <0>1 or 1>0> send\|hear\|drop <why> #<n> <bytes>` | what became of a packet of the simulated link |
| `FAIL <why>` | the run cannot go on |

`do input <line>` gives one line of an [input script](../bedrock/input_script.c)
without its time. `state` has `now`, `period` (a refresh), `presented`, `shown`,
`shown_at`, `live` and `cell<slot>`.

### A motion at an exact time

A frame shows a motion at the time it is presented, on the vblanks' grid of 60 Hz.
The scene tree and `shot` are of the frame last **shown**, one refresh later. So
give the input where a vblank falls on the wanted age, run to that age, and wait
for the frame to be shown:

```text
find width "box at \S+ (\S+)x\S+ .* color 3c003b943b713b5f radius \d+ \[input\]"

aim 90ms
mark maximize
do input down left
do input up left
run maximize+90ms
until " shown "
expect width == 1141
tree maximize
shot maximize
```

```mermaid
sequenceDiagram
  participant S as Scenario
  participant H as Home
  participant D as Display
  S->>H: press, at 1093 ms
  Note over H: the motion starts at 1093 ms
  H->>D: present 12, at 1183 ms: its age is 90 ms
  D->>S: shown 12, at 1200 ms
  S->>S: tree and shot of frame 12
```

[home_motion.sim](../tests/sim/home_motion.sim) does this for Home's grip, Skyview,
the full screen and a reversal in flight. An input given while a frame is under way
is read with the next frame, so a reversal starts there and not at its input.

### The link

`simlink=1` on a line without init gives cells 0 and 1 a UDP Channel each, as init
gets with `quic=`, at 10.0.0.1 and 10.0.0.2. What one sends the other hears
([bedrock/sim_link.c](../bedrock/sim_link.c)). No socket is opened.

```mermaid
flowchart LR
  A["cell 0<br/>std.quic.transport"] -->|datagram| Q["queue<br/>bytes"]
  Q -->|full| D["drop full"]
  Q -->|rate| W["wire<br/>latency, jitter, reorder"]
  W -->|loss| L["drop lost"]
  W -->|"arrival, an event"| B["cell 1<br/>std.quic.transport"]
```

Each direction has its own settings, changed with
`do link <0|1|both> <setting> <value>` for the packets sent from then on:

| Setting | Unit | At first |
|---|---|---|
| `latency` | a duration | 10 ms |
| `jitter` | the most a packet is late by, a duration | 0 |
| `rate` | bytes a second | 12,500,000 |
| `queue` | bytes that may wait for the wire | 65,536 |
| `loss` | packets of a thousand | 0 |
| `reorder` | packets of a thousand that take the latency twice | 0 |

The cells run before the first order, so what they send at the start goes by the
"At first" values. The packet on the wire is not in the queue: on a free wire one
goes however short the queue is.

`state` counts what a direction did, `link0` being cell 0's: `.sent`, `.heard`,
`.overtaken` (of those heard, the ones that came after one sent later),
`.full` (dropped at the queue), `.lost`, `.unheard` (the receiver's Channel was
full or gone) and `.waiting`, the bytes in the queue now. Bytes are the
datagram's, without IP and UDP headers. At most 512 packets are under way in a
direction. The rest are dropped as by a full queue.

[network_congestion.sim](../tests/sim/network_congestion.sim) runs two ends of
`std.quic.transport` over it ([tests.sim_link](../src/tests/sim_link.g)). They skip
the handshake and hold keys they were given, so packet protection, loss recovery,
congestion control and streams are the shipped ones and the TLS exchange is not
in it.

### What is the same in each run, and what is not

The events, their times and their order are the same for one scenario, seed and
build, on any load of the host. Outside that:

- **`cpuTicks` and `CNTVCT_EL0`.** A cell reads the counter without a call, so it
  sees the host's time. Code whose course depends on it does not repeat.
- **Shared Memory.** Two cells never run at once, so a race on shared words is
  not shown. The orders tried are those of whole steps between calls.
- **A cell that polls without an end** fails the instant as a runaway after
  4,194,304 steps, by its name. One that loops without a call fails as a stall
  after 20 s of the host's time.
- **The host's GPU** works in host time. An instant ends only once it has
  answered all it was asked, so when it finishes does not show. How many batches
  the GPU's cell took does, so what that cell prints is no event. Pixels differ
  between machines, so a trace has only the number of a `shot`'s frame.
- **The machine's memory.** How many cells may run and how large Bedrock's tables
  are come from what Linux says is free at the start. A run that reaches one of
  those limits may be refused at another cell or page the next time.
- **Building source.** The Mac's compiler runs on the host's time, so a simulated
  run has none.
- **The host itself** is simulated nowhere: its scheduler decides how long a run
  takes and not what it does.

`sim=` is refused beside words that reach a person, another machine or a secret:
`cachekey`, `window`, `panel`, `input`, `dhcp`, `quic`, `quic_client`, `peer`, `vault`,
`gardenap`, `replicator`, `storeowner`, `system`, `restart`, `slot`, `pi5debug` and
`bootreport`. It needs a line of binaries and a blank store. More than 256 cells
end the run. A boot without the word opens none of this.

## Replicas

`_build/replicas` runs three devices of one project through saves, forks,
publications, closes, late work and full disks, with records that arrive late,
twice or in another order, records that no device would write and power that
goes in the middle of a write. It compares what each device shows with what it
showed before, with the other devices and with the records in its store.
`gmake _build/replicas.ok` builds and runs it on a Mac, and `gmake test-host`
has it. What passed in one worktree [is not run
again](running.md#several-worktrees-on-one-mac) in another with the same explorer and
scenarios. CI runs all of it. In one of five scenarios that the explorer makes, the devices
share a filesystem without branches in place of a project. Home keeps a person's files in one.

`_build/replicas-small` is the same explorer over the same filesystem, compiled
with room for 9 files in a branch and 12 in all that are open, 48 saves and 28
changes of files, in place of 16,384, 65,536, 1,024 and 35,844. So one scenario in four ends with a device that has no room for what
the others made, because of a [limit of a project](file_system.md#branches-of-a-project).
Without branches nothing refuses the change after the 28th. The device ends, and the
explorer calls it a fault. With 35,844 no device comes to that.

```sh
_build/replicas explore 1 1000
```

| To | Run |
|---|---|
| see what a scenario does | `_build/replicas run <scenario>` |
| try each order in which the devices can take their turns | `_build/replicas orders <scenario>` |
| stop each write of each operation, by power or a refusal | `_build/replicas stops <scenario>` |
| make scenarios from seeds | `_build/replicas explore <first seed> <seeds>` |
| do what the build does with kept scenarios | `_build/replicas check <scenario>...` |

```mermaid
flowchart LR
  E["replicas.c<br/>makes, orders, stops,<br/>compares, reduces"] -->|one command| D
  D -->|all that it shows| E
  subgraph D["A device: one process"]
    A["replica.g<br/>a client"] -->|std.fs| F["sys.fs<br/>as it ships"]
    F -->|records| H["replica_cell.c<br/>the cell's calls"]
  end
  H --> S["store<br/>commits, the last<br/>durable one marked"]
  E -->|"takes the power, refuses a write"| S
  D -->|"records and contents,<br/>by sys.fs.peer"| O["the other devices"]
```

The filesystem is the one that ships. The compiler gives the C for a cell, and
that C is compiled for the Mac ([tests/sim/replica.g](../tests/sim/replica.g)).
Records go between devices by the frames that a paired link uses
([src/sys/fs/peer.g](../src/sys/fs/peer.g)). The explorer has no model of what
a project should hold. It knows which saves exist, reads the rest from the
devices, and works out from what a device shows how its next operation may
answer and what it may change.

### What it checks

| Of | It must hold that |
|---|---|
| **an operation** | it succeeds unless what the device shows stands in its way, such as a name that is taken, and then says which. If the store refuses it, it says that there is no room or that the store failed. It does what was asked to its file or branch, and changes no other |
| **a file open for writing** | it is saved over what was there when it was opened, wherever it has been moved since. If somebody saved it or removed it in the meantime, or took the name of a new one, the save is refused and says which. That is also so if the file looks as it did, since its device changed it and changed it back |
| **a copy from another project** | all of it arrives or nothing does, in the folder it was sent to and with the contents it had. It can replace the file that was there when it was asked for, and is refused if another took the place, or left it and came back. Asked for again, it is not made twice. A packet that was changed, or signed for another place, is refused. What is refused leaves no contents in the store, but for [a known fault](https://github.com/playbit/garden/issues/1108) without branches when the store refuses a write |
| **a revision** | it has the same files, names and contents for good, on every device and at any time. A device that gave its contents up may say `Unavailable` |
| **a branch** | it only gains saves, unless power took some that were not durable, or the event that gave them to it |
| **a publication** | it shows all its saves or none. It is refused unless it holds every save that the branch shows |
| **a close** | who has it never shows the branch again. Each save that it had not seen is offered as late until an entry goes on from it, and can be opened whole on some device. What is offered as one fits in a branch, and two saves that fit together are not split. A device offers what it can't open only when it can open none of the branch's late work, except for what a publication brought together with a save that can't be opened. It doesn't offer again what a closer saw or somebody took to another branch, unless a publication brought it back. At the end a device goes on from all of it, and then no save is missing |
| **a name** | a new branch never has the File ID of an earlier one, whatever its name |
| **a receipt** | it says whether the operation was done and to which file, after a restart too, and no other branch has it. Devices use the same request IDs, and none takes another's save for its own |
| **recovery** | an acknowledged save is durable, and is there after the power went. A record leaves a device only once it is durable there |
| **an interrupted operation** | it wrote its one record or none, and its receipt says which. If the record is there, all that was asked is done |
| **collection** | Main can always be read, and once everyone has heard every close, so can each open branch. An open view and a pinned revision read as before, or better: contents that were given up can come back. A device that could open a late save still can while it is late |
| **delivery** | devices with the same records show the same. A record sent twice changes nothing. No device refuses another's record, or contents that it has |
| **a made-up record** | it is refused, or left for later as it names something that is not there. Either changes nothing. Or it is one that some other writer could have made. Then it is kept as it was sent, is there after a restart, and every other device takes it too. It is never in the name of the device that gets it, and its new files have IDs that the link allows |
| **a limit** | what does not fit is answered `Full` and changes nothing. What fits by what the device shows is not, but for a move when few changes are left. A record that does not fit is left for later. What is closed gives all its room back |
| **the end** | once everyone has heard everything, all agree, before and after a restart, and can go on. If a device had no room for all of it, everyone deletes files, and then they agree. That is not asked of devices without branches, where a deletion gives no room, nor of one whose journal has little room left for saves or changes, or that shows a made-up name which no operation can give |

A selection of a whole revision and the choice between two saves of one file
are different things. A branch has one revision, which holds all the saves
that its concurrent publications selected. Within it each file's name, place
and contents are resolved apart, so a rename and an edit both stay.

### Scenarios

A line is a device and an operation. A register `r0` to `r3` keeps a revision
that was looked at, and a slot `s0` or `s1` keeps a session open:

```text
0 look Main r0
0 fork Anna r0
0 save Anna a 1
1 sync 0 0
0 close Anna
1 save Anna b 2
0 sync 1 0
0 late r1
0 fork Ben r1
```

`edit s0 a` opens a file for writing in a session and `finish s0 4` saves it,
with other things in between. `create` is an `edit` that wants no file there.
`bring Anna a Ben` copies `a` from branch Anna to the same path in Ben, through
two sessions as an app does.

A first line `plain` gives every device a filesystem without branches. All its
files are on `Main`, and what makes, closes or looks at a branch is not there.
`bring Main a Main` asks for a file to replace itself, which is refused.

`await s0 d` reserves a place in a session for a copy from another project, and
`arrive s0 7` brings it, with other things in between. Those are the two halves
of `std.fs.copybetween`. The other project is made for this one copy, in a
process of its own, and holds `d` with files of value 7 and up. Its files have
the same File IDs as some here. `forge s0 <n>` sends the packet with one bit
changed or, from 900 on, the last packet again if there was one.

`send <device> <n>` brings one record from another device, `sync` all of them
in an order that the number gives. `lie <device> <n> <how>` makes records up,
one after another, until the device takes one. Each is a record that the other
device has, in the name of a writer that no device is and with one or two
things in it changed, which `how` chooses. Only the last of 24 has nothing else
changed. Damaged contents can come with it, or word that some of Main's were
given up. `run` says which one was taken.

`cut <n> <keep>` takes the power at a write of the device's next operation and
keeps some of what was not yet durable. `refuse <n> <why>` has the store refuse
one instead: 0 is a full disk, 1 an error and 2 a full table.

A scenario that fails is made smaller while it fails the same check, and is
written to `_build/sim/`. Each process stops after five. A scenario worth keeping goes into
[tests/sim/replicas/](../tests/sim/replicas), where `check` runs it as it is, in
each order if those are at most 10,000, and with each stop. A first line `# fails: <check>` marks a known
fault. That one is only run as it is, and `check` fails once it passes, so the
mark goes with the fault. Those in `small/` are for `replicas-small`.

The `answers` at the end of a report is a hash of all that the devices said.
Two runs of one build give the same.

### What it leaves out

- **Two things at once in one device.** A device ends one operation before the
  next, so races between its sessions are not tried.
- **Packets, connections and time.** Frames arrive whole. The live link has
  [its own tests](running.md#tests-by-subsystem).
- **Accounts.** Devices are paired by an operator's grants. Membership, epochs
  and private contents are not here.
- **The source of a copy.** The other project has only Main, and nothing stops it
  or changes it while it sends. Nothing is copied from a device to it.
- **Parts of a filesystem without branches.** It gets no made-up records. Copies
  come to it from a project, and from nowhere else. Those with accounts, which
  take copies by other code, are not here either.
- **Changes at a copy's place that nobody sees.** What was there can have left and
  come back between two records of one sync, or while its folder can't be listed.
  So if it is there in the end, the copy may be refused or not.
- **Contents that nothing finds.** A power cut can take the record of a save or copy
  and leave the contents. So can a store that fails to drop them. What a device
  receives isn't checked for this.
- **Two places for one copy, and the last File ID.** Each copy asks for one place,
  and no device runs out of the IDs that it gives to files.
- **Two stories.** Nobody tells two devices different things under one name. On
  a [paired link](kvts.md#5-in-a-cell) the other end can use a writer's name
  for two records, or a File ID for two files, and devices that heard different
  ones first then stay apart. It can also say that it gave up contents of an
  open branch, which then can't be read here.
- **Aliases, branches in one another and ordinary files beside them.** Neither a
  client nor a made-up record makes one.
- **The limits in their real size.** Only `replicas-small` comes to them. The one
  on files that merges moved in open views is out of its reach too. No scenario
  fills a client's open handles or the service's sessions.
- **Large files.** Every body fits one block of the store.
- **The store below a commit.** A commit is whole or gone, which is what the
  [storage world](#storage) tests.
