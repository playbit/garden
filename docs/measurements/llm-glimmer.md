# 2026-12-22, Muse Glimmer 1.5 and Qwen4-G in Home tasks, passes, latency and memory

Keep Qwen4-G v8b as Home's default. On the same M4 Pro and inference
engine, both fine-tuned models solved 18 of 20 fresh tasks. Median time
to the first complete code block was 1.14 s for Qwen and 5.44 s for
Glimmer. Speculative decoding brought Glimmer down to 4.10 s. Glimmer's
text weights and adapter took 15.75 GB on disk against Qwen's 33.52 GB.

In the [native Qwen experiment](#qwen-on-demand), reading n-gram rows
on demand saved 10.73 GiB of GPU buffers with identical answers.

## What ran

We used the [v8b evaluation](https://github.com/playbit/garden/pull/405)
at Garden [ae8f503b](https://github.com/playbit/garden/commit/ae8f503b6d4025691bc7d2c91c0f0bc60cd41b12).
Two 48 GB M4 Pro Mac minis had 16 KiB host pages. The full comparison
ran on macOS 27.2 and the reasoning comparison on 27.0.1. Inference ran
on the Mac. The grader replayed Home's requests, draft edits and compiler
feedback. It ran the behavior checks in disposable Garden VMs with
Linux 7.3.3, 4 KiB guest pages, four vCPUs, 2,048 MiB and EL0 cells
without nesting. On each Mac all 20 reference solutions passed and all
20 deliberately wrong controls failed at runtime.

We ran llama.cpp `fb8774a` on Metal, one slot, greedy decoding, one
run per configuration. Qwen used Home's thinking-off template. Glimmer
used `low`. Only stock Glimmer received the [G primer](../lang-primer.md).
The context held 12,288 tokens. The grader allowed 512 visible tokens
per fresh answer and 1,500 on the other suites. Glimmer had another
1,536 tokens for reasoning and formatting. We discarded the initial
Glimmer runs with a duplicated start token and reran with one.

## What passed

Each pair counts passes on the first answer and after compiler retries.
The first three suites check behavior. The last checks compilation alone.

| Model | Fresh G and Home, 20 | Earlier G and Home, 19 | Legacy G, 42 | Functions, 90 |
|---|---:|---:|---:|---:|
| Qwen4-G v8b | 16 → 18 | 12 → 14 | 34 → 34 | 61 → 67 |
| Glimmer 1.5 with primer | 0 → 0 | 3 → 5 | 0 → 2 | 7 → 20 |
| Glimmer 1.5 with G adapter | 17 → 18 | 10 → 11 | 36 → 37 | 52 → 62 |

Both fine-tuned models passed eight of ten fresh G tasks, all five Home edits
and all five repairs, preserving the earlier helper on each repair.
Glimmer alone solved `harbor-loan`, Qwen alone solved `rail-poll`, and
both missed `cancel-earliest`. The three earlier tasks Glimmer lost were
`bookends`, `folio-numbering` and `museum-claims`. Five functions compiled
only with Glimmer and ten only with Qwen. With one run per configuration,
small differences in pass counts give little evidence of a general advantage.

## Time to checked code

On the 20 fresh tasks, rates and time to the first complete fenced block
are medians per attempt, including prompt processing for the block.
Model time is the mean per task including retries. The last column sums
generation and compiler or draft checks per task for the 17 tasks all
three solved. It gives the median and range across those tasks. It
excludes fixture setup, graph commit, guest execution and display.

| Model | Attempts | Prefill, tokens/s | Decode, tokens/s | First block | Model time | Through check |
|---|---:|---:|---:|---:|---:|---:|
| Qwen4-G v8b | 23 | 449 | 56.4 | 1.14 s | 1.39 s | 4.08 s (3.49–6.98) |
| Glimmer with G adapter | 24 | 110 | 15.5 | 5.44 s | 7.47 s | 8.45 s (7.21–15.25) |
| Same, with DFlash-2 | 24 | 112 | 33.3 | 4.10 s | 5.37 s | 7.07 s (6.11–10.75) |

DFlash-2 proposed up to seven tokens per step and added 1.88 GB on
disk. It preserved all 20 answer sequences. Median time to the first
visible text stayed at 3.00 s with and without it. Qwen took 0.39 s.
The tokenizers and chat headers differ.

## Reasoning effort

The other Mac repeated the fresh suite at the usual settings and at
`xhigh`. At `xhigh` we used a 16,384-token context and Garden's 8,192
generated tokens per attempt, retaining the 512-visible-token cap.

| Model | Effort | First → final | Attempts | Generated tokens | Mean model time per task |
|---|---|---:|---:|---:|---:|
| Stock Glimmer with primer | low | 0 → 0 | 40 | 4,468 | 27.02 s |
| Stock Glimmer with primer | xhigh | 1 → 1 | 46 | 109,192 | 367.16 s |
| Glimmer with G adapter | low | 17 → 18 | 24 | 1,168 | 7.42 s |
| Glimmer with G adapter | xhigh | 17 → 18 | 24 | 1,168 | 7.29 s |
| Qwen4-G v8b | off | 16 → 18 | 23 | 1,016 | 1.38 s |

Stock Glimmer used its reasoning channel on all 46 `xhigh` attempts.
Two ran out of tokens before an answer. The G adapter went straight to
the answer on all 24 attempts at `xhigh`, producing the same answers as
at `low`. Qwen4-G at `xhigh` never closed its thinking channel on 40
attempts. The parser delivered no final answers, so we exclude that run
from the capability comparison.

Two separate controls on macOS 27.2 used the same 20 tasks.
Opening the reasoning channel in the prompt for the G adapter at
`xhigh` gave 15 → 17 passes and 11.21 s per task, with one empty answer.
Meta's `muse-inference` 0.1.0rc7 with stock Glimmer, DFlash-2, the primer,
`low` and a 2,048-token reply limit gave 1 → 1 and 30.24 s per task.

## Qwen on demand

The [native q4 harness](../../tools/qwen4/q4.c) prints 19.96 GiB of
GPU weights before uploading four n-gram buffers totaling 11,520,222,192
bytes. In an isolated build at `ae8f503b` we reversed the GPU gather from
local commit `040a56cd6`. For each token, the CPU selected the 16 rows
from the mapped GGUF, dequantized them and wrote 2,048 floats to the
GPU. The 33.52 GB file stayed on disk and touched pages could still
become resident.

| Native q4, full comparison Mac | GPU weights | Ready | Mean model time per task | Fresh, first → final |
|---|---:|---:|---:|---:|
| Full table on GPU | 30.69 GiB | 43.86 s | 3.00 s | 15 → 17 |
| Rows on demand | 19.96 GiB | 27.45 s | 2.68 s | 15 → 17 |

Both runs returned identical visible answers over 27 attempts. The
full-table run came first. With only one run per build we cannot
separate page-cache effects from the cost of uploading the table. These are
host harness results. We did not port either experiment to the Garden
cell or measure long contexts.

For comparison, sampling the llama.cpp server's resident set every
three seconds on the fresh suite on macOS 27.0.1 gave peaks of
22.66 GiB for Qwen and 15.31 GiB for tuned Glimmer at the usual
settings. Those process samples are separate from GPU buffer sizes.

## Glimmer training

One Modal B200 trained a rank-16 LoRA on the [BF16 model](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B/tree/4bc2b4050e6e7ea0d989131dbe55d7eb5b1a72aa).
We rendered v8b's training and validation conversations with Glimmer's
chat template at `low` effort. The 4,096-token limit kept 11,301 of
11,306 training rows and 278 of 279 validation rows. Only the final
assistant continuation contributed to loss. Training used PyTorch
2.16.0, Transformers 5.27.1 and PEFT 0.22.0.

We adapted the query, key, value and output projections in all 52 text
layers, with alpha 16, no dropout, four examples per step and 50 warmup
steps to a learning rate of 0.0002 followed by cosine decay. The final
checkpoint had the lowest validation loss, 0.20068 after one epoch,
2,826 steps and 6,476 s.
Modal attributed $15.47 to preparation, the smoke test and training,
excluding transfer and storage.

At inference we applied the 58.8 MB FP16 adapter to
[Meta's Q4_K text GGUF](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-GGUF/tree/916bf4e6737f6e99751310a7d4c569f21da516aa).
The adapter's SHA-256 is
`df6fcd7febd269b55eae505d0aa8471c8e138b81d3783e9cb804ddd19fe9b699`.
The adapter and aggregate results are on the `glm` volume under
`/glimmer15-1222-a/results/`.
