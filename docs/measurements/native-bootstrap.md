# 2026-12-18, N8.0, rebuilding the native backend

At `6fe2b218`, the C-built seed and all three native stages produced
the same **577,632 bytes** for the compiler, including the flat header
and trailer. The SHA-256 was
`d815b53a4ed500135a9122b43ef4fe84279da500a4efd8707ff7bfc8385cd446`.
They agreed on the nine other builds and all 68 N7 linker replies,
including diagnostics and the exact 4 MiB output. The driver includes
the linker fixture entry. This measures reproduction from checked
input. Reproduction from source still requires the G frontend.

## Fresh cell cost

Run `python3 -Bu tests/compiler/bootstrap.py --measure` after `gmake`.
After qualification and a warm-up pair, alternate seed and compiler 3
for ten pairs. Boot a disposable VM per side. Times run from starting
the compiler through receiving the reply and awaiting exit. They
exclude the host peer transport, boot, checking and cache admission.
Each row shows median and range for ten jobs per side. Guest memory
figures are **upper bounds** on peak RSS after exec, from Linux
`wait4`. [Bedrock starts each cell](../../bedrock/task.c#L276) with
`CLONE_VM` and `VFORK`. Linux 7.3.3 [retains the high-water mark of
the old address space](https://github.com/gregkh/linux/blob/v7.3.3/fs/exec.c#L916-L921)
and [includes it in the reported maximum](https://github.com/gregkh/linux/blob/v7.3.3/kernel/sys.c#L1894-L1929).
Even a small compilation can therefore report Bedrock's peak before
exec. These readings cannot isolate the memory used by each workload.

| Build | Bytes | Seed ms | Native ms | Seed bound MiB | Native bound MiB |
|---|---:|---:|---:|---:|---:|
| driver | 577,632 | 256.12 (247.69–263.00) | 463.85 (456.70–486.81) | 19.30 (19.13–19.40) | 19.42 (19.25–19.55) |
| stock | 215 | 3.84 (1.86–8.03) | 4.01 (2.57–12.20) | 21.49 (21.25–21.58) | 21.61 (21.38–21.70) |
| edited | 307 | 4.58 (1.75–12.39) | 5.29 (2.92–11.11) | 21.55 (21.25–21.58) | 21.61 (21.38–21.70) |
| tests.hello | 25,184 | 6.05 (2.62–9.27) | 5.69 (3.70–15.83) | 21.58 (21.44–21.71) | 21.67 (21.50–21.85) |
| sketch | 554,592 | 139.80 (134.30–148.45) | 221.98 (211.24–238.65) | 21.59 (21.44–21.71) | 21.71 (21.54–21.85) |
| sys.home | 1,973,904 | 707.54 (690.48–723.92) | 1169.01 (1127.97–1192.68) | 21.59 (21.44–21.75) | 21.75 (21.54–21.89) |
| sys.quic | 487,216 | 153.78 (147.26–162.20) | 216.16 (208.74–229.89) | 22.22 (21.86–22.49) | 22.24 (21.62–22.61) |
| sys.gpu | 146,560 | 23.40 (21.86–26.28) | 33.30 (31.99–36.65) | 22.32 (21.86–22.65) | 22.24 (21.62–22.61) |
| sys.vault | 336,192 | 78.19 (76.21–81.72) | 108.52 (101.63–117.31) | 22.32 (21.86–22.65) | 22.37 (21.62–22.64) |
| sys.compositor | 888,848 | 307.77 (300.03–312.53) | 530.17 (495.80–540.40) | 22.32 (21.86–22.65) | 22.39 (21.62–22.64) |

The native compiler was 44% larger and took 81% longer to rebuild
itself at the median. It took 65% longer on Home. The ranges for
Hello and both runtime pages overlap. Keep the installed compiler
and authenticated reuse. A crossover needs the [paired end-to-end
experiment](native-qualification.md) including Source and verification.

The same caveat applies to the parent. Its reported RSS bound was
19.09 MiB (19.00–19.29) over 20 measured boots. Adding the largest
parent and child readings gives an upper bound of 41.94 MiB for the
pair. Shared pages count twice and the peaks need not coincide. Source (946,536 bytes on disk) never started.
The host C frontend ran once per program before the first boot.
Reading the tree, checking, late validation and exporting the
compiler took 134.6 ms and peaked at 64,962,560 bytes on macOS.
Home took 200.5 ms and peaked at 69,910,528 bytes. These are single
observations of separate processes, excluded from the pairs.

## Frozen inputs

Mac17,7, 18 CPUs and 128 GiB, macOS 27.2 (26B123), 16 KiB host
pages. Virtualization.framework, nesting off, four vCPUs, 2 GiB,
Linux 7.3.3 with 4 KiB pages. Apple clang 21.0.0 and Homebrew LLVM
23.1.5. Kernel 4,913,160 bytes and measurement initramfs 150,523,904
bytes. The image retains the installed tools. Only init, the test
parent and the selected compiler run. No guest compiler port, Source
or LLVM jobs. The parent alone holds the test peer.

- `tests.compiler.rebuild.main` source hash
  `bd26532f20c3a7143618a09e722e4da09ed9ed741ee6910bcc91363d0a9be52e`,
  text hash `351ef80440c241ba97c5dc29e72f4c26be18bbe6a5aa67fd521fbbf11762d96d`,
  program hash `473ecc44a3e95482f687792d94c76b3e9868cafa0e6bf53d394b5271ccb56693`.
- Checked stream 1,121,928 bytes, SHA-256
  `b47ea469d02f068535bb074312b7539e8ebd38e064ca046f09ec396193f3554f`.
  C-built seed 400,796 bytes, SHA-256
  `354ac8f75a55d5736998c0a665252c3437f5e4fa3528b9d423d1a78c0ddcb865`.
- Mac ISA `0x1097fb`, 34-byte target descriptor, stock runtime
  703 bytes, SHA-256
  `71d6fc4a97f3ade34168ed1bfe3464390bb97a7aefa2129960b6953a13164c1c`.
  The 215 and 307 byte native runtime builds are separate workloads.
- Ordered SDK 627,628 bytes including length words and the native
  slot, SHA-256 `bceb8b4f95e48e1bba523677103a8b30822860985cd2c8e070a37e5efa4e734b`.
  In order, cell assets, binary_cache, div, hcall, heap, inventory,
  kv, mem, obj, record, record_extent, replica, space, stack, window,
  selectable start, task, then cell-lib sha256, aes, kv, kvt, kvts,
  schema, civil, then the generated program, then native support,
  stack, codec, persist, coro and context. The
  [test](../../tests/compiler/bootstrap.py) prints each object size
  and digest, each checked program and each selected executable.
