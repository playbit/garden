# 2026-12-17, changing the root on a prepared store

Two headless G roots booted from the same small initramfs. Returning
to the first program resumed its committed counter. **Preparation and
activation still used separate management boots.** The small archive
alone cannot set up a blank machine or repair a damaged store.

Garden `23b82c8a`, Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host
pages. Virtualization.framework, no nesting, Linux 7.3.3 with 4 KiB
guest pages and EL0 cells. One disposable 512 MiB sparse store.

| Uncompressed file | Bytes |
|---|---:|
| Linux Image | 4,913,160 |
| Development initramfs | 160,045,568 |
| Packaged loader | 47,238,656 |
| Experimental initramfs | 408,064 |

The archives serve different purposes. The packaged loader can prepare
systems. The experimental archive contains Bedrock, the cell launcher
and three filesystem entries. The disk holds the trusted G first cell
(90,422 bytes) and programs A (94,748 bytes) and B (63,378 bytes).
Neither test program uses external assets.
The kernel, disk and runtime memory are separate from archive size.

## Repeat the experiment

1. After `gmake`, follow the [bootstrap test](../../tests/bootstrap.py)
   to import and stage a `system.main` with the matching Bedrock digest
   and `type Startup = rec ready wchan int`. For A, increment, commit
   and print a persistent integer before sending 1 on `boot.ready`.
2. Filter `_build/loader.list` to the five paths `/dev`, `/dev/console`,
   `/proc`, `/cell` and `/init`. Run `_build/linux/gen_init_cpio` on that
   list. Save the kernel, archive, Bedrock and launcher SHA-256 digests.
3. Boot the trial by hash twice with the small archive and once with
   the packaged loader (four vCPUs, 2 GiB). Activate A through the
   management boot with the compiler port disabled. Check confirmation
   on visit 4. Boot the small archive twice without a hash (one vCPU,
   512 then 256 MiB). Check visits 5 and 6.
4. Import B, which prints a different message, sends readiness and exits.
   Stage and activate B, then stage A by its original hash and activate
   it again. Use the normal staging tools with the compiler available
   for both stages. After each activation cold boot the small archive
   on one vCPU at 256 MiB without a compiler port or network. Check
   the current root hash, output, readiness, clean exit and unchanged
   foundation digests. A printed 7 on activation and 8 on cold boot.

This tests [reuse](../system.md#reusable-boot-media) on a Mac VM.
Offline return without restaging, setup from empty media, device
identity, display, touch, Pi boot and power remain separate tests.
