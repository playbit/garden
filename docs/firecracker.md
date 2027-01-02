# Garden on Firecracker

A Linux arm64 host boots Garden in a Firecracker VM. The intended host is
one Graviton EC2 instance running it as a [Nitro
Sandbox](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/amazon-ec2-nitro-sandboxes.html).
The guest is Garden's own: its Linux with the task mapping interface,
Bedrock as PID 1 and the cell launcher. Firecracker, disks, sockets and
AWS stay on the host, called the parent. The system has no desktop and no
share of a checkout.

```mermaid
flowchart LR
    C["garden on a Mac"] <-->|"ssh • garden host"| H
    D["Batch driver"] <-->|"forwarded peer.sock"| R
    subgraph P["Parent: Linux on Graviton"]
        H["garden host"] <-->|"agent.sock, up to 32 clients"| R
        R["run.py"] -->|"config, exclusive lock"| F["Firecracker"]
        R -->|"console.log, state.json"| L["RUN, one directory a boot"]
        S[("STORE, raw")]
    end
    subgraph G["Garden VM"]
        B["Bedrock"] --> K["cells"]
    end
    F --> G
    B <-->|"virtio-blk, flushes kept"| S
    B <-->|"vsock 7001 agent, 7002 peer"| R
```

## Build and test

On an Apple silicon Mac with the [kernel build dependencies](../linux/build.sh):

```sh
gmake
gmake firecracker
python3 tests/firecracker/test.py
```

The second command leaves [the boot media](../host/firecracker/package.sh) in
`_build/firecracker/bundle`: a kernel, four small initramfs archives, the
runner, the service and their digests. With the same tools, the same source gives the same
bytes. The parent needs only that directory, Python and Firecracker 1.18 or
later.

The test runs [a stand-in](../tests/firecracker/standin.swift) for
Firecracker on Virtualization.framework. It checks the runner, the guest's
vsock ports and the store on the Mac. A VMM with a script stands in for the
failures that a healthy guest does not show. The stand-in has
no UEFI, ACPI or `ttyS0`. If QEMU is installed the test boots the kernel
there with those three. Neither is Firecracker. For that run the same test
on the parent with `--vmm firecracker`.

[Workers for accounts](hosting.md) is a service on top of this runner.

## Boot

[`run.py`](../host/firecracker/run.py) boots one VM and exits with its result.

```sh
truncate -s 256M store
python3 run.py --dir r1 --store store Image hello.cpio "-- /hello"
```

- **The store** is an existing raw file or block device of at least 256 MiB
  and the guest's only disk, `/dev/vda`. The runner refuses a missing one, a
  symlink and one that another boot holds. The lock lasts as long as the VM,
  even if the runner is killed. That VM then has no timeout and nobody to end
  it: kill the `vm_pid` in its `state.json`. Firecracker drops a guest's flushes unless
  the drive says `Writeback`, so the runner always does.
- **A staged system** boots from its store with `root.cpio` and the line
  `system=ROOT`. [`stage.py`](../tests/firecracker/stage.py) stages one on a
  Mac, where the trusted build is. The root is the caller's choice and the
  boot is not a [verified installation](source-build.md#verified-installations):
  an earlier copy of the store, put back, boots just as well.
- **RUN/agent.sock** carries the guest's [agent records](../cell/agent.h).
  [`agentport.py`](../host/firecracker/agentport.py) shares the one guest
  stream among up to 32 clients, a request at a time, as `vzrun` does.
  **RUN/peer.sock** carries the peer's raw bytes for one client at a time and
  refuses a second at once. A boot has its own directory, so an earlier boot's
  client cannot reach it.
- **A worker** is `service.cpio`: init and a gateway, with no Source, desktop
  or compiler. It boots with `gateway=0 first=1 -- /gateway /start`. The
  ordinary CLI can `garden push` a program to it over the agent stream and
  `garden start` it by the SHA-256 of its bytes. That hash names an
  executable. It is no claim that a given source was built into it, which
  takes a verified installation. The host has no key for one, and the worker
  refuses a start that asks for a trusted build.
- **Shutdown.** On SIGTERM the runner ends its clients and sends the gateway
  `AGENT_HALT`. It kills the VM ten seconds later if it still runs, and at
  once if there is no agent stream. SIGUSR1 kills it at once, also during a halt.
  A systemd unit needs `KillMode=mixed`, or systemd ends Firecracker before
  the guest can halt.

`state.json` gets a stage as the guest reaches it: `started`, `kernel`,
`bedrock`, `peer`, `agent`, `ended`. `agent` means that the guest opened the
stream. Only an answer, such as `AGENT_PONG`, shows a working gateway. A
running service without one has `bedrock` and no `agent`. When a boot ends it gets an `outcome`:

| Exit | Outcome |
|---:|---|
| 0 | `completed`: every cell exited 0. Where init ends the run, init did. `halted`: an orderly stop, whoever asked. |
| 1 | `a cell failed`: its exit was not 0, or Bedrock ended it. Where init ends the run, only init counts. |
| 2 | `Bedrock never started`, `Bedrock ended before its cells did`, as in a deadlock, `Firecracker failed`, `the guest reset itself`, `killed`. A refused start says why and has no RUN. |
| 3 | `timeout` |

The guest's exit status leaves the VM only on its console, so the outcome is
read from there. Cells print to the same console, so a hostile cell can forge
it. Ask the gateway for cell results where that matters.

## Manage it from a Mac

[`garden host`](../host/firecracker/garden) answers the five requests of [an
instance on another machine](m6.md#an-instance-on-another-machine). Put the
bundle on the parent, its `garden` on the `PATH` ssh gives a command, and make
an instance there:

```sh
mkdir -p ~/garden-instances/dev && cd ~/garden-instances/dev
truncate -s 256M store
echo '{"memory": 256, "cpus": 1, "initramfs": "service.cpio", "line": "gateway=0 first=1 -- /gateway /start"}' > instance.json
```

Then `garden boot -n parent/dev` works from the Mac, and so do the CLI's
operations that ask nothing of Source. This worker has none: it refuses
`garden run` of a program's name, `src`, `start` by name and `build` at a ref.
Give it a program with `push` and `start` by hash.

`garden boot -n parent/dev system=ROOT` boots a root the store has staged. A
boot keeps running when the login ends. The store is all that one boot leaves
the next. `python3 tests/firecracker/host.py` checks this on the
Mac, with two clients at once.

`garden host only NAME...` limits a key to those instances. It is not a limit
inside them: who may connect has the whole agent stream, and can run programs
in that guest and stage and activate a system there.

## Direct mode

Without `--kvm` the runner asks for a sandbox in direct and debug mode.
Direct mode lets the parent read and write guest memory. Debug mode is what
gives a sandbox its console. **Run only our own trusted jobs this way.**
Confidential mode needs virtio drivers with
[device memory buffers](https://github.com/firecracker-microvm/firecracker/blob/main/docs/nitro-sandboxes/getting-started.md),
which Garden's kernel does not have.

## A batch of programs

The compiler image reads the peer stream, so the ordinary
[batch driver](source-build.md#building-outside-garden) can feed a VM on
another machine through a forwarded socket.

```sh
python3 run.py --dir r2 --store scratch --memory 2048 --timeout 0 Image compiler.cpio "peer=0 first=1 -- /batch /first"
python3 tools/native-build.py --connect peer.sock --jobs 1 --tree src --out DIR tests.hello.main
```

Tests that are compiled and run there, by several checkouts at once, have
[a command of their own](test-batch.md).

## One disposable parent

[`parent.py`](../host/firecracker/parent.py) launches a single Graviton EC2
instance ready for sandboxes and takes it down. **It spends money.** Agree
the account, the region and the limit first.

```sh
python3 host/firecracker/parent.py up --profile P --region R --subnet S
python3 host/firecracker/parent.py down --profile P --region R
```

`up` refuses to run while an earlier parent exists and prints the ssh command
of the new one. The machine powers off by its own timer `--minutes` after its
first boot, and powering off terminates it with its disk. Until `up` has seen
that timer, `up` is what ends the machine, whether it fails or is stopped. If
this Mac is cut off in those first minutes, run `down` as soon as it is back.
With `--ap ADDRESS` the parent also takes TCP 443 from
[one access point](hosting.md#reaching-it-from-an-access-point).
`down` ends the machine at once and fails unless nothing is left in that
region of that account.

Nitro sets sandbox memory aside at boot (`nitro_enclaves.mempool=` on the
parent's kernel line) and gives a VM all of its RAM and vCPUs from its start
to its end. `/dev/nitro_enclaves` belongs to root: use `sudo`, or give the
file's group to the login that `garden host` runs as.
