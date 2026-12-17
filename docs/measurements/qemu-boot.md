# 2026-12-17, booting a prepared G root on QEMU virt

Garden `f21dd611`, staged root repeated on `ad005153` with a fresh
store. Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host
pages. Virtualization.framework for preparation, then QEMU 11.0.3
TCG, two virtual CPUs, 512 MiB, no nesting. Same unmodified arm64
Linux 7.3.3 Image (4,913,160 bytes), 4 KiB guest pages and Bedrock.

The kernel found `vda1 vda2`. [Bedrock](../../bedrock/main.c) opened
`/dev/vda2` (534,773,760 bytes). The current slot supplied the trusted
G first cell (88,194 bytes) and root (94,748 bytes). The counter
committed visit 1 on the Mac VM and visits 2 and 3 on successive QEMU
boots. Both logged G root readiness and clean exits. The bytes before
and after partition 2 had unchanged SHA-256 digests across those boots.

## Repeat

1. Follow the [headless experiment](reusable-boot.md#repeat-the-experiment)
   with a disposable 510 MiB store. Stage A and activate it immediately.
   Wait for visit 1, confirmation and shutdown. Generate `root.cpio`
   from the five entries in that experiment (408,576 bytes here).
2. Make a disposable 768 MiB raw image with GPT and 512-byte sectors.
   Reserve LBAs 2048–526335 as an unformatted EFI System Partition
   with a sentinel. Use 526336–1570815 for the raw Garden partition.
   Copy the stopped store into partition 2 once. Hash the first 257 MiB
   and last MiB before and after each boot.
3. Run twice on the same image, without a root override.

```sh
qemu-system-aarch64 -machine virt,accel=tcg,gic-version=3 -cpu max \
  -smp 2 -m 512 -no-reboot -display none -monitor none -serial none -nic none \
  -device virtio-serial-pci -chardev stdio,id=con -device virtconsole,chardev=con \
  -device virtio-rng-pci -drive if=none,file=garden.raw,format=raw,id=store \
  -device virtio-blk-pci,drive=store -kernel _build/linux/Image -initrd root.cpio \
  -append 'console=hvc0 driver_async_probe=virtio-pci store=/dev/vda2'
```

Separate direct boots with a test binary added to the archive ran
`tests/hello` to exit 0 and `tests/counter` on an initially empty
second partition to 1 at generation 2 and 2 at generation 3.

QEMU received the kernel and archive from the host. This establishes
store reuse for a matching build. [Disk-only firmware boot](../machines_plan.md#boot-media-by-target),
installation, platform rollback, compiler access and Pi hardware remain
untested here.
