# 2026-12-09, the model a blob constant: 33.5 GB mapped and uploaded

The llm cell read the model, a 33.5 GB public blob, 2 MiB at a time
through a session of `sys.fs` that init gave it on a Channel of its own.
It now names the model with a blob constant, `sys.llm.MODEL`, which the
cell maps whole, and the engine uploads the weights to the GPU from where
they lie. This entry times the load, before and after.
[The model plan, step 15](../llm_plan.md#2-steps) ·
[Mapping a whole body](../file_system.md#mapping-a-whole-body)

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB, with
`driver_async_probe=virtio-pci` on the kernel line. The Mac was shared
with other sessions. Each boot waited until no other Garden VM had run
for 15 s, but others started beside some of them.

## The workload

`tests.llmengine` in the llm role, with `sys.fs`, the gateway and the gpu
cell, on an incognito clone of a 64 GiB store holding the source graph
and the model's blob ([recipe](../running.md#a-models-gguf-in-a-store)).
It parses the GGUF's header, uploads the model's tensors with
`std.wgpu.queue.writebuffer`, builds the pipelines, and runs three
prompts against q4's ids. `main` is 3b695b05, and the change is the
commit that makes the model a blob constant, on it. That was before
#138 moved a store blob's map from the cell's start to its first read,
which this workload makes at once. They were booted turn and turn about,
`main` first. Both builds make the same op list (digest `3721f785…`)
and give q4's ids on all three prompts.

## Results

| Boot | Header | Upload of 32,950,004,208 bytes | The cell's exits | The cell's wall time |
|---|---|---|---|---|
| `main` | 1,085 ms | not done in 300 s | | |
| change | 1,004 ms | 30.8 s, 1,068 MB/s | 88,878 | 45.7 s |
| `main` | 1,252 ms | 62.0 s, 531 MB/s | 640,126 | 79.2 s |
| change | 1,190 ms | 32.6 s, 1,010 MB/s | 88,919 | 47.5 s |
| `main` | 1,458 ms | 46.0 s, 716 MB/s | 640,129 | 62.4 s |
| change | 1,066 ms | 26.6 s, 1,240 MB/s | 88,947 | 42.6 s |

The change loads the model in 27 to 33 s, where `main` took 46 to 62 s,
once more than 300 s. The cell makes 551,000 fewer exits, about 35 for
each 2 MiB range `main` read through its session, where the change's
reads are the faults that open a 16 MiB extent and load a 2 MiB block.
Prefill and decode are the same: 306 to 362 tokens a second over 1,022
and 2,830 tokens after, 315 to 329 before, and 73 to 100 ids a second
both.

`sys.llm` itself, after the change, loaded the model in 40.5 s
(`tests.llmask`) and 42.9 s (Home) in the same hour, booted before these.
An earlier boot of the change gave 45.3 s.
