# 2026-12-17, offline assets through a change of confirmed build

Run `gmake`, then `python3 tests/boot-assets.py` on an Apple silicon Mac.
This extends the [disposable prototype](boot-assets.md) on `f21dd611`
with the C first cell and the [previous confirmed build](g4-return.md).
Mac17,7 M5 Max, macOS 27.2, 16 KiB host pages, Virtualization.framework
without nesting, Linux 7.3.3 with 4 KiB guest pages, EL0. Disposable
512 MiB disk, 256 MiB and one vCPU for the ordinary boots.

## What changed on disk

The test filters the loader list once to `/dev`, its console, `/proc`,
`/cell` and `/init`. The 408,576-byte cpio and 4,913,160-byte kernel
stay fixed throughout. No application list, system catalog, compiler,
host share, build port or network is needed for those boots. The C first
cell comes from the slot. It starts a G root that spawns a child. Only
the separate management boots need the development image. The test
uses its share once more to damage a stopped copy of the disk.

| Build | Public bytes required by root and child | Catalog in the binary cache |
|---|---:|---:|
| A | 78,776 Inter | 78,832 |
| B | 78,776 Inter + 65,536 panel | 144,408 |
| C | 78,776 Inter | Same digest as A |

Logical bytes, excluding Space and index overhead, source, executables
and the original filesystem blob. Each catalog has 16 bytes plus 40 per
distinct ID before the payloads. A and B together cost 223,240 bytes.
The shared font appears twice. In exchange, a build needs one existing
slot entry regardless of its number of assets. A program without blob
constants needs none. The ordinary archive omits the full 6,867,798-byte
development catalog. A desktop in `tests/boot-source.py` retained
6,696,400 catalog bytes after collection, close to the full size.

## Lifetime and failure checks

1. Confirm A. B changes only the child. Its panel is the bytes 0 through
   255 repeated 256 times. Verify its ID is absent from the development
   image. Staging fails and the selection stays unchanged.
2. Supply the panel with `garden blob put`. Stage B, check its catalog
   digest against an independent pack with `tools/system-assets.py`,
   force collection and activate. Cold boot B and check every panel byte
   before the root signals ready. Return to A with `system=previous`.
3. Stage A over trial so only the previous header retains B. Force
   collection again. One unreferenced object disappeared. B's catalog
   `8c184a1c9fa87970395ed7295419f64d1872c63a25e22dbc43c4cacd8bd7ac06`
   remained. Return to B and back to A offline.
4. Delete just that index entry on a copy. Returning to B fails before
   starting a root. An ordinary boot still runs A. On the intact disk
   confirm C, collect and check that B's catalog disappears.

**Use the existing closure.** Selection and confirmation can treat the
catalog like any other retained dependency. This removes the image
requirement for these boots. It costs a verified copy in init and, when
the image lacks coverage, private copies for publication and root start.
It does not provide shared asset pages. A large desktop may benefit from
keeping the image catalog for sharing. The [original measurements](boot-assets.md)
of cold time and memory used a different first cell. The separate G
bootstrap and on-demand provisioning remain work before shrinking the
default loader.

## Desktop check

At `2d8835f8`, stage the six-second `sys.desktop.root.run` wrapper in
`tests/boot-source.py` over a copy of `src` without tests, C or `.base`.
Use the built Bedrock and Source digests in `platform.g`, leaving Home
unchanged. Collect and halt management. Run the following once with
the five-entry archive above and once with `_build/loader.cpio`.

```sh
GARDEN_BUILD_PORT=0 _build/vzrun _build/linux/Image "$archive" \
  "console=hvc0 driver_async_probe=virtio-pci system=$root" \
  2048 4 "disk=$disk" gpu=1 timeout=20
```

Both boots presented Home, composited the first frame, signaled root
readiness and exited with status zero from init. Both started seven
cells. The trace showed init, the root, Source, clipboard, GPU relay,
gateway and Home. The root runs the compositor. This desktop asks for
Source even without a build service. The build retained the same
6,696,400-byte catalog after collection. The small archive can therefore
run a real display workload as well as the headless test.
