# Fixed Channel placement experiment

See the [findings and proposed semantics](design.md). Read this as an experiment against Garden `d575165b`. The existing language specification and mailbox ABI remain in force. The [measurement entry](../../docs/measurements/channel-placement.md) describes the machine and results. Scope is [B2](../../docs/project.md#6-milestones-after-m0), especially [acceptance items 1 and 2](../../docs/mailbox.md#11-acceptance), plus C3 grants and select. This experiment does not implement the proposed C1 shared ring or change Bedrock storage.

## Reproduction

From the repository root on a Garden development Mac, use a fresh build and an idle host. All derived trees, the private image and raw logs are under `_build/investigation`. Give each series a new directory name.

```sh
gmake
./run.sh incognito=1 _build/tests/hello.bin
./run.sh incognito=1 _build/tests/channel.bin
python3 tools/channel-study/inventory.py
python3 tools/channel-study/build.py
python3 tools/channel-study/build.py cpu
python3 tools/channel-study/fixed.py
gmake -f Makefile -f tools/channel-study/study.mk study
python3 tools/channel-study/run.py smoke
python3 tools/channel-study/run.py quiet series
python3 tools/channel-study/run.py report series
python3 tools/channel-study/run.py cpu costs
python3 tools/channel-study/run.py cpu-report costs
./run.sh incognito=1 _build/tests/hello.bin
```

For a separate test Mac use a fresh directory named `garden`, the same relative paths to `run.sh`, `tools/channel-study/run.py`, the built and signed `_build/Garden.app`, its `vzrun` and `garden` symlinks, `_build/linux/Image`, `_build/initramfs.cpio`, `_build/tests/hello.bin`, `_build/tests/channel.bin`, `_build/investigation/study.cpio` and each `_build/investigation/*/app.bin`. Create a fresh sparse store there following the Makefile. The test VMs use disposable clones.

- `build.py` generates ordinary G in a copy of the source tree. It adds two NOP markers to the C for the timer helper. Only `forced` calls the existing `g_promote` after each empty constructor and verifies both capabilities. `cross` passes endpoints to a child, `local` uses ordinary coroutines. Check `study.g` and `study.g.c` in each output directory.
- `study.mk` follows the offline-network example in the root Makefile. Only the diagnostic image links a private copy of cell.c. Its counters are global to that benchmark VM. **Only use it with these benchmarks**. It treats every NOP as a marker. In particular, run hello and the behavioral cases on the stock image.
- `run.py` rejects an incorrect message count, payload byte count, wrong live-cell or child-sender count, creation during exchange, unexpected local doorbells, incomplete tests and missing successful parent exit. Each series runs all six orderings. The quiet gate waits for two one-second intervals with at least 85% idle before every boot. `shared` records the same load data without gating.
- `fixed.py` is a separate proof of concept. It rewrites only emitted C and is intentionally pinned to these emitter shapes. It substitutes a direct Bedrock constructor, refuses export of a local endpoint and strips graph traversal, migration, special retry and diagnostics. It leaves grants, clone, pull, ordinary ROOM and pending completions in place. The placement maps are hand written for the fixtures. In `fixed.g` the three depth-two sites are marked for export. In `tests.room` both depth-64 finish queues stay local. Depth is **not** a suggested placement rule. This is neither a general inference pass nor a proposed syntax implementation.

Run the following behavioral programs on the stock image and check guest output including exit codes. The late variants give the pending delivery task an extra turn before Cancel. Compare `late-client` and `late-relay` in both orders. The second uses Bedrock for the intermediate rendezvous as well as the mock client inbox. Check the printed ordering even on success. The model controls exercise the real LLM service functions without loading a model.

```sh
for name in fixed-mixed ping-current ping-all room-room select_send-all cancel-local cancel-all model-current model-local model-all late-local late-all late-client late-relay late-relay late-client; do
  ./run.sh incognito=1 "_build/investigation/$name/app.bin"
done
```

## Creation sites

The [inventory](inventory.py) emits file, line and declaration for every G constructor in the system and library. It scans tracked G source only, excluding comments, text fixtures, imported boot endpoints, raw mailbox opens and compiler-internal event queues. These counts are source sites, independent of instantiation, inlining or dynamic frequency. The classifications are an audit of the callers in this revision. A local classification is not a proof for all future callers.

| G group | Local | Export | Provider-dependent | Evidence |
|---|---:|---:|---:|---|
| sys.desktop.root | 0 | 11 | 0 | Device reply and two init gifts, gateway boot and nested grants, GPU boot, Home boot and both control directions |
| sys.desktop, sys.home and home.llm | 17 | 0 | 0 | In-process compositor, account and model relays, placeholders, per-turn wakeups. Some variables also hold imported ends |
| sys.llm | 8 | 0 | 0 | Jobs, client relay, cancelable output, bounded control replies, renderer and acknowledgments |
| sys.gpu, sys.quic | 3 | 11 | 0 | Stream and connection grants and raw reply gift cross. Events and dispatcher handoffs stay |
| sys.ap and subnamespaces | 16 | 4 | 0 | Body reader to fs plus two byte paths and a lifetime end to the link cell. Account, retry and link-owner control stay |
| sys.link | 2 | 6 | 0 | Opening, attached endpoints and paired close notifications pass in generic records. Worker completion stays |
| sys.fs and subnamespaces | 14 | 0 | 5 | Journal, session retirements, local worker requests. See provider case below |
| sys.gateway and service | 10 | 0 | 0 | Local relay, acknowledgement, dummy inputs and service packet |
| sys.clipboard, replicator, ui_gallery and vault | 7 | 0 | 0 | Guards, events, painter requests and completion |
| std.fs, std.quic, std.ui.image | 0 | 5 | 0 | Session requests and replies, two connection reply sites and a GPU reply via sendraw |
| std.http3.peer, scene.host, scene.worker, start, vault, wgpu | 8 | 0 | 0 | Coroutines, local locks, event streams and completion |
| Total | 85 | 37 | 5 | 114 system and 13 library sites |

`sys.fs` can receive an AP provider at boot or create a coroutine for web reads. The same [transfer request](../../src/sys/fs/transfer.g#L173) carries a reply writer and a done reader. Upload has [another pair](../../src/sys/fs/shared.g#L112). Choose exportable for these four in shared code. Then [the web worker's body reader](../../src/sys/fs/web_read.g#L80) goes in an exportable reply even on the coroutine route, so mark it too. This explains the conservative estimate of 42 explicit sites. A local-only web specialization could keep its own queues, at additional code cost.

Representative programs among the other 290 constructors in 55 test/example files:

- [fetch](../../src/tests/fetch.g) keeps all five local including a reply nested in a request passed via a global. [ask](../../src/tests/ask.g) passes a new reply writer to the other cell per request. [actors](../../src/tests/actors.g) exports all three including cloned worker ends. [scene_modes.worker](../../src/tests/scene_modes/worker.g) exports both to its own worker cell. [prog_spawn](../../src/tests/prog_spawn.g) needs exportable ends even on paths testing failed starts.
- [room](../../src/tests/room.g) has nine exported sites and two depth-64 local finish queues. [mail_grants](../../src/tests/mail_grants.g#L212) uses depth 17 for local reports. [co_tail](../../src/tests/co_tail.g#L47) sends a variable buffer. [lend](../../src/tests/lend.g#L195) exercises a borrowed grant in a local buffer and a later change in placement.
- [Link](../../src/tests/link.g) has 35 sites, including a fresh private reply path per offer, nested optional generic ends and local completion queues. The link forwards frames. It does not send Garden handle numbers over a network.

Outside the G constructor count, the C call sites in `apps/init.c` (16), `apps/source.c` (one) and `cell/kv.c` (one) already make Bedrock Channels directly. So does the G runtime's raw duplex mailbox offer. C callers matter to any queue redesign.
