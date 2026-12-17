# Boot the filesystem from a private record

Run `tools/immutable-study/run.sh` from the repository root on the
[Garden build Mac](../../docs/running.md#build-dependencies). It exports
`0c631bb4aa6fd8dcb975b124063ca7ce4ccecc3d` and builds with GNU make.
Keep the printed temporary directory for the two build logs, per-boot
consoles and disks, and the summary in `results`. All images and stores
are disposable. No profile, existing disk or working source is an input.

[prepare.py](prepare.py) adds device counters, instruments the current
binary read loop and includes [owner.c](owner.c) in init after compiling
`sys.fs.main`. The trusted choice of role, size and B is fixed in that
init. The fixture knows exactly one candidate. It uses init's actual
named pin as the durable selection and tests a closed set of stores.
Never run this init on a person's installation.

[exercise.py](exercise.py) makes a minimal archive per run. Init, the
launcher, Bedrock and a real G client travel in it. Slot zero's path
selects the test. Seed runs supply the filesystem there. Other runs
carry Hello as a placeholder so Bedrock can assign the same slots and
supply the usual mount nonce. The driver checks that those archives
exclude the filesystem bytes. Init drops the placeholder and starts
the verified object through the existing role wiring. A client writes
and synchronously closes a 36,174,296-byte file. No checkout share,
compiler port or network adapter is attached.

| Selector | Behavior |
|---|---|
| v | Existing v3 store_artifact and object_for |
| m | Same v3 disk and binary read loop, with the Memory writer mapped as destination |
| b | Local descriptor and body in a private record of init, verified into mapped Memory |
| z, s, f | Format the index, install, or boot and serve the client |
| l, r | Two readers and two cells. Release the last reader after or before the last cell |
| h, p, a | Stop halfway through staging, after durable payload, or after durable pin |
| u, t | Stop after unpin and a live sweep, or after durable retirement |
| g, e | Require unselected bytes and collect them, or require absence |
| x, d | Substitute one byte after hashing the stage, or require rejection on read |

For each cut the guest prints a marker and waits. The driver kills only
its own runner, waits for exit and reopens that same disk in a fresh VM.
Every successful assertion in the guest leads to a marker checked by
the driver. A missing marker fails the run even on a normal VM poweroff.
Meter triples are cumulative store read requests, requested bytes and
allocated bytes. The last number comes from the store's page count less
its free pages, times 4,096. Compare the same phase across runs. A
retirement can precede the ownership walk freeing pages.

[Results and decision](../../docs/measurements/immutable-executables.md)
