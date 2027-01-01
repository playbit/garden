# Workers for accounts: playbit.host/1

An account asks for a Garden worker of a named size, uses it for a limited
time and gives it back. It can also have an instance of its own that stops when
it has no work and wakes with what it stored. This is the service behind that, on one parent whose
machine is there already. It counts use and takes no payment. Nothing runs it
in production.

The [AP](../ap/protocol.md) signs the account in and carries
its streams. The service owns the workers. What runs in a worker is an ordinary
Garden program, sent over the [agent stream](../cell/agent.h) or the compiler's
[peer stream](firecracker.md#a-batch-of-programs). The service knows neither builds nor tests.

```mermaid
flowchart LR
    G["Garden client"] <-->|"service stream"| A["AP: signs in, names the account"]
    A <-->|"Unix socket, one connection a stream"| S
    subgraph P["Parent"]
        S["service.py"] --- L[("ledger: owner, quota, status, usage, launches")]
        S -->|"systemd-run, deadline"| U
        S <-->|"LIFE.sock"| R
        subgraph U["one systemd unit a worker"]
            R["run.py"] --> F["Firecracker: Garden"]
        end
    end
```

## The boundary with the AP

The AP connects to the service's Unix socket once for each stream it admits and
sends `01` and the 16 bytes of the acting account. The service answers one byte
within five seconds:

| Byte | Meaning |
|---|---|
| `41` | opened |
| `43` | this account has no use of the service |
| `44` | the account has 8 streams open, the most at once |

`42` is the AP's own, for a service that is not there. After `41` both
directions are the client's bytes. No record below names an account, so a client
cannot choose who pays. Whoever can connect to the socket can name any
account. Its mode is 0600, and nothing but the AP, or [what carries the AP's
connections here](#reaching-it-from-an-access-point), may run as its owner.

An open connection is the account's admission. The AP closes it when the
account signs out or is revoked, and the service looks for that right before
each effect. The end of what a client sends means that the client is gone, so
**a client keeps its sending side open while it wants answers**. What it sent
just before it left may be dropped. Closing a
stream ends that stream and nothing else.

The service reads up to 16 MiB ahead of what the guest takes, so a batch for the
compiler can be sent at once. A client with more waits, and the AP ends a
stream that waits for 5 seconds. Before the stream is a guest's, a client that
sends more than 64 KiB ahead of its answers loses the stream. A peer stream is one batch: after a client left
in the middle of its own, the next one may get 0 and then the end.

## Records

Every record is `u32 type, u32 size` and `size` bytes, little endian, as in
`cell/agent.h`. The [fields](../host/firecracker/hosting.py) and a
[whole exchange as bytes](../tests/firecracker/hosting.json) are beside the
code. The client sends a request and reads up to its `DONE` before the next one.

| Request | Fields | Answer before `DONE` |
|---|---|---|
| `ACQUIRE` 1 | request, size, system, seconds | `ALLOCATION` at each state, until ready or over |
| `LIST` 2 | | an `ALLOCATION` for each of the account's, at most 64, held ones first |
| `INSPECT` 3 | allocation | its `ALLOCATION`, and a `LAUNCHED` for each launch |
| `RELEASE` 4 | allocation | `ALLOCATION` at each state, until its capacity is back |
| `LAUNCH` 5 | allocation, boot, request, `struct agent_start` | `LAUNCHED` at each state, then `OUTPUT` |
| `OUTCOME` 6 | allocation, request | the same as `LAUNCH`, for one that exists |
| `CONNECT` 7 | allocation, boot, port | none. After a `DONE` of 0 the stream is the guest's. |

`DONE` 104 has the request's type and a result. Any result but 0 means that this
request had no effect.

| Result | | Result | |
|---|---|---|---|
| 0 | done | 6 | refused: no such size, system or port, too long, or a flag it may not set |
| 1 | malformed, and the stream ends | 7 | stale: the guest has another boot by now |
| 2 | no such allocation or launch of this account | 8 | the worker is over |
| 3 | the request ID was used with other values | 9 | the worker had its one launch |
| 4 | the parent is full, or the peer stream has its one client | 10 | the worker is not ready |
| 5 | the account has all the workers it may have at once, or had all it may in 24 hours. Or the allocation has all its launches, or has answered all the requests it may. A named instance gives it also while 16 launches are running, and takes more when one ends | | |

Another account's allocation gets 2, like one that never was.

## An allocation

The client makes a random 16-byte request ID and keeps it before it sends
`ACQUIRE`. The same account and request ID always give the same allocation,
whatever became of it, so a client that lost the answer asks again.

```mermaid
stateDiagram-v2
    [*] --> booting: capacity reserved
    booting --> ready: gateway answers PING, or the peer port opens
    booting --> stopping: failed, released, expired
    ready --> stopping: released, expired, guest ended, runner lost
    stopping --> ended: unit, runner, VM and store lock are gone
    ended --> [*]
```

The deadline is `seconds` after the request was accepted, boot included. The
reason says why it stopped: 1 released, 2 expired, 3 failed to boot or was not
ready in 60 seconds, 4 the guest ended by itself, 5 the runner was lost, 6 it had
no work. The first reason stays, so a second
`RELEASE` changes nothing and answers the same.

**Capacity** is reserved with the record and comes back when the runner's lock,
the unit, the VM and the lock the VM has on a disposable store are all gone. A
worker that does not end keeps its capacity.

**A daily limit** holds what an account's workers leave on the parent's disk.
Every allocation of the last 24 hours counts, also one that failed or was
released at once. Asking again with the same request ID does not, nor does a
request that is refused. A wake of a [named instance](#a-named-instance)
counts, and a request that joins it while it is up does not.

An ended worker leaves less than 1 MB, for `retain` seconds and up to an hour
more. So those of one account take at most `daily` MB for each day or part of
one in `retain` + `seconds` + 1 hour: with 100 a day, one day of `retain` and
ten minutes of `seconds`, 200 MB. Running ones come on top. The ledger keeps
less than 2 KB for each allocation for good. An allocation of a named instance
adds 10 KB for each launch for that time. Of a launch 1.2 KB stay for good, and
0.2 KB of each request that it answered. At the most that is 11 MB and 1.5 MB.

**Usage** is the reservation from ready to the end of service: vCPU-milliseconds
and memory byte-seconds. The time a worker takes to start and to stop is not
counted, nor is any after the deadline. A worker that never was ready used nothing.

**A boot** is one life of the guest. A guest can start itself again inside its
VM, and the cells of the new life have the same slots and incarnations as the
old ones. So [run.py](../host/firecracker/run.py) makes a random ID and a socket
of its own for each life, and that socket reaches this life or nobody. Every
`CONNECT` and `LAUNCH` names the boot it means.

The agent stream of `CONNECT` takes what inspects the worker, puts binaries in
it and stops, pauses and resumes its cells. The service answers any other record
with the gateway's own refusal. A start is a `LAUNCH` and an end is a `RELEASE`.

## A named instance

A system in the configuration can have a store of its own, an account and a
size. Then it is an instance: it keeps what it stored and uses no machine while
nobody needs it. An allocation is one stretch of it being up.

- **Wake** is `ACQUIRE` with its name as the system. If it is up already the
  request gets the allocation there is, with that one's deadline, and so do
  several that come at once. An `ALLOCATION` has the `request` that began it,
  so a client that joined knows it by the allocation. While it stops, the answer
  waits for that and then starts a new one. The account's limits hold for every
  wake. So an account whose instance wakes often needs a `daily` to match, or its
  owner waits for what is stored there. One that is left to stop by
  itself after 30 seconds can wake at most 2,880 times a day. One
  allocation answers 1,024 requests. `LIST` names it too, and leaves no record.
- **Stop** is `RELEASE`, its deadline, or the end of its last work. It halts in
  order, which flushes its store. Nothing wakes it but an `ACQUIRE`.
- **Stopped** it has no allocation that is held, so there is no VM and no use to
  count. `LIST` and `INSPECT` read the ledger and wake nothing.

It takes up to 1,024 launches an allocation, 16 of them at once. The binaries pushed
to it are in its store, so after a wake nobody sends them again. A boot is never
used twice, so what a client held of the last one is refused.

**Without work** for `idle` seconds it stops, with reason 6. Work is a launch
whose end is not in the ledger yet, and every cell in the guest that is not one
of those that manage it. So a program that sleeps, waits or is paused keeps it
up, as does one it left behind and one whose watch was lost. So does each piece
of a `PUSH`, which tells of a launch to come. A client that is just connected
does not, and what it has not read of a result is kept here.

The service asks the guest for its live cells when it gets ready, when its last
launch ends and before it stops. While a program lives that nobody watches it asks
every second.

```mermaid
sequenceDiagram
    participant C as Client
    participant S as service.py
    participant G as Guest
    Note over S,G: ready: these cells manage it
    S->>G: START
    G-->>S: COMPLETED, output, kept
    S->>G: which cells live?
    G-->>S: just those. The time begins.
    Note over S: idle seconds without a launch
    S->>G: which cells live?
    alt a LAUNCH comes meanwhile
        C->>S: LAUNCH
        S->>G: START, and it stays up
    else none did
        G-->>S: just those
        Note over S: in one step: no launch since, stopping
        C->>S: LAUNCH: 8, over
        S->>G: halt, flush
    end
```

Only the service can start work, and it takes no launch between the guest's
answer and the record that it stops. So nothing is under way that the answer
missed. If the guest does not answer it stays up. If other cells than the ones
in the configuration run when it gets ready, the service cannot tell what is
work. Then `ALLOCATION`'s flags lack 1, it does not stop by itself, and the
deadline ends it.

A start that comes too late gets 8 and had no effect. The client acquires again
and launches in the new boot. The service does not do that for it: what the
client knew of the last boot may no longer hold.

The store is outside HOME, whose disk may go with the parent. run.py locks it, so
a wake fails while anything else has it.

## A launch

A lost answer to a start leaves a client unable to say whether the program ran.
So the service sends the start, watches it and keeps the result. A disposable
worker takes one launch, a named instance many. The binary goes in first, by `PUSH` on an agent stream.

| State | |
|---|---|
| 1 waiting | recorded, and not sent to the guest |
| 2 pending | may have been sent. `cell` and `incarnation` are set once the guest named them. |
| 3 completed | with the exit code. `evidence` is 1 when the watch saw the end and 2 when it was read from the guest later. |
| 4 refused | the guest did not start it |
| 5 unknown | sent, and nobody can say how it ended |
| 6 never sent | the worker was over first |

The state goes from waiting to pending in the ledger before a byte goes to the
guest, and only while the worker is ready with that boot. The service sends it
once. The same request ID with the same bytes observes the launch, `OUTCOME`
does so without them, and other bytes get 3.

The watch is the service's. When a client's stream ends, the watch goes on. When
the watch is lost, because the service ended or its connection broke, the guest
can still tell how that very cell ended. It [keeps the logs](m6.md#6-the-inspector)
of the last 32 such cells whose slots were taken by others. If it cannot, the
launch is unknown. A worker that ended well does not make it a success, and
nothing sends it again.

`OUTPUT` is `struct sys_log_header` and up to 32 of `struct sys_log_chunk`: the
last lines, 8 KiB at most. It is kept for `retain` seconds after the end. **A
completed launch without `OUTPUT` lost it.** One that printed nothing has an
`OUTPUT` without text. The exit code is certain in both. An output is lost when

- others took the slot of the program, and then those of 32 more started here
  that ended and whose logs nobody has read either,
- the guest ends, starts again or does not answer in the 10 seconds after the program ended,
- or nobody asked within `retain` seconds.

A program with more to say hands it over on a stream of its own.

## When something dies

| What ends | What happens |
|---|---|
| A client or the AP | The worker and its launch go on. The client asks again with the same IDs. |
| The service | The workers go on to their deadline. A new service reads the ledger, finds the units and goes on. |
| The runner | Systemd kills what is left of the unit. The allocation is lost and its capacity comes back. |
| Runner and service | The same, when a service is back. |
| The parent | Its workers are lost. A new service counts their use up to when the last one saw them, at most 10 seconds before the end if it was running. |
| Nothing, at the deadline | The runner halts the guest. If it does not, systemd stops the unit, and what is left after 15 seconds is killed. |

The deadline needs neither the service nor the runner. The runner has it as a
time of day and starts nothing after it. The unit's `RuntimeMaxSec` is for a
runner that hangs. It counts from when systemd started the unit, so only a start
that was late and then hangs lasts longer, by as much as it was late. A service that comes back to a record without a unit gives that
allocation up as failed, and the client asks for another under a new ID. A unit
that starts late cannot win: the service took the boot's directory, which run.py
must make itself.

An account that is revoked loses its streams within a minute, and at once when the
AP hears of it. Its workers stay until their deadline.

## Run it

```sh
gmake && gmake firecracker
python3 tests/firecracker/service.py          # every case, with real guests
python3 tests/firecracker/service.py --serve  # stay up for another client, and print the socket
```

On a Mac the VMs run on Virtualization.framework through the same
[stand-in](../tests/firecracker/standin.swift) as the runner's own tests, and
[systemd.py](../tests/firecracker/systemd.py) takes the place of systemd. On Linux
the suite uses the real ones, as root, with `--vmm firecracker`, and `--kvm`
where there is no Nitro.

On a parent, `python3 service.py HOME CONFIG SOCKET` runs from the unpacked
[bundle](firecracker.md#build-and-test). HOME is 30 bytes or shorter. CONFIG is JSON:

| Key | |
|---|---|
| `ap` | the user that owns the socket, when that is not the service's own |
| `vcpus`, `memory` | what all workers together may hold, in vCPUs and bytes |
| `sizes` | name: `vcpus` and `memory` |
| `systems` | name: `initramfs` in the bundle, Bedrock's `line`, and `port`, `agent` or `peer`. A named instance also has `instance`. |
| `instance` | its `account`, `size` and `store`, the names of the cells that manage it as `management`, and `idle` in seconds. All are needed, and 30 is a good start for `idle`. |
| `accounts` | account in hex: `workers` at once, `daily` in any 24 hours and `seconds` at most. Without one of them the service does not start. |
| `retain` | seconds to keep outputs, and the last 64 KiB of a console. With `daily` it sets [how much disk](#an-allocation) to have. |
| `run` | more words for run.py |

`python3 ledger.py HOME` prints every allocation with its account, times,
launches and use, a line of JSON each.

## Reaching it from an access point

The AP connects to a Unix socket on its own machine. For a parent elsewhere, OpenSSH
carries that socket, and neither end's program knows. The AP's machine connects
out, so nothing new reaches it.

```mermaid
flowchart LR
    subgraph X["The AP's machine"]
        A["garden-ap"] <-->|"its group's socket"| L["garden-ap-link@host: ssh -L"]
    end
    subgraph P["Parent"]
        D["sshd on TCP 443, for the AP's address and key"] <-->|"as garden-ap"| S["service.py"]
    end
    L <-->|"one SSH connection, the parent's host key pinned"| D
```

1. On the AP's machine make a key for this link. It stays there.
2. Copy the [bundle](firecracker.md#build-and-test) to the parent, and the key's public half. CONFIG
   has `"ap": "garden-ap"` and the accounts that may use it. As root,
   `provider.sh CONFIG KEY.pub ADDRESS`, with the address the parent sees the AP
   come from. It starts the service and the sshd, and prints the parent's host key.
3. On the AP's machine install [the link](https://github.com/playbit/garden-ap/blob/main/deploy/README.md#a-service-on-another-machine)
   with that host key, and name the service's socket to the AP.

**Whoever has the AP's key can name any account** of those in CONFIG, as the AP
itself can. That is all the key is good for. [provider.sh](../host/firecracker/provider.sh) gives
it an sshd of its own that takes this key from one address and opens the service's
socket and nothing else: no program, file, port or other socket.
On Ubuntu stopping the parent's own sshd takes `/run/sshd` away from both. Then
`systemctl restart garden-host-sshd` brings the link back.

**A link that is cut** ends its streams on both sides within 20 seconds, with
three unanswered questions. Until then the parent cannot hear that an account
signed out. A request that it already has may go on, and so may one that was on its way. While there is no link the
AP answers `42`. A stream that ended is [a client that left](#when-something-dies):
its worker and launch go on, and the same IDs find them when the link is back.

**SSH tells of a stream's end behind its last byte.** The service reads requests as
they come, so it hears of it as soon as it has read them. On a stream that is a guest's it stops reading
16 MiB ahead of the guest. Of an account that signed out with more than that under
way, about 2 MiB can still reach the worker that it has. That starts no program and
no worker.

```sh
# Linux with systemd, sshd, KVM or Nitro, to throw away. AP is a garden-ap checkout.
sudo python3 tests/firecracker/link.py --kvm --ap AP
```

It installs both ends on one machine and checks what the key cannot open, that
another account finds nothing, a cut link, a lost answer to a launch, and each
part starting again under a worker.
