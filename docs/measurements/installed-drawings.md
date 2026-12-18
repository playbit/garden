# 2026-12-18 · Personal on the installed development desktop

On an Apple M5 Max running macOS 27.2 with 16 KiB host pages, I used
Virtualization.framework, four vCPUs, Linux 7.3.3 with 4 KiB pages, EL0
cells and no nesting. The disposable profile used a sparse 1 TiB disk.
The launcher stages in its temporary VM and boots the installed desktop
with 4 GiB of RAM. The window was offscreen at 1280 × 800. Other builds
ran on the Mac. Base `8ea7a7cb`.

## Startup

Run `gmake` then `python3 tests/dev-installed.py`. It uses a private copy
of the runner and a temporary profile. The launch time runs from invoking
`./run.sh dev installed offscreen=1` until the command returns after
confirmation. Personal is the elapsed time from the same start until
the first observed **Your first drawing** in `garden tree`. This checks
that Home has heard from its private filesystem. The first frame alone
can show a cached index. The tree query runs after launch returns, so
the times are upper bounds. Count `cc-service: build ` records separately
in the installer and the running desktop consoles.

| Profile and operation | Launch | Personal | Installer jobs | Desktop jobs |
|---|---:|---:|---:|---:|
| A, first install | 199.047 s | 199.057 s | 8 | 0 |
| A, restart 1 | 1.166 s | 1.175 s | — | 0 |
| A, restart 2 | 0.894 s | 0.904 s | — | 0 |
| A, restart 3 | 0.920 s | 0.930 s | — | 0 |
| B, first install | 206.677 s | 206.686 s | 8 | 0 |
| B, restart without checkout source or apps | 1.061 s | 1.070 s | — | 0 |
| C, first install | 163.618 s | 163.628 s | 8 | 0 |
| C, restart 1 | 1.010 s | 1.018 s | — | 0 |
| C, restart 2 | 0.871 s | 0.880 s | — | 0 |
| C, restart 3 | 1.178 s | 1.188 s | — | 0 |

A used the launcher directly with an empty profile. Its installer published
`disk.img` at 197.845 s. B used the test above with an existing private
key. Both used the same composition before the change to handling a
returned preparation channel. C repeated A on the final image. The disk
appeared at 162.605 s. All three profiles started `drawings.g.bin.files`
(976,820 bytes) from the selected desktop.

Under heavy concurrent compilation three
earlier attempts at A hit the compiler's 120 s limit on Home. Each left
the profile without a disk. I retried after load fell, with the same
limits. These successful times exclude failed attempts.

## Two saved programs

I followed [Try a private pen](../running.md#drawings-in-home) on A and C
with `network=0 service=0` and the local build port. Opening Personal
took zero jobs. The first New Drawing took 19.01 s on A and 16.83 s
on C including naming, waiting for the canvas and two compiler jobs. Show Source and Save Draft
needed none. Try Privately added two. Keep as Copy added none.

The original used `sketch.window.main` at `0c4874a465a2` and radius 3.
The copy used the draft at `49bf4ab43e86` and radius 5. I closed both
views, halted and ran the installed launcher again. It returned in
1.194 s on A and 0.873 s on C. Both reopened with zero compiler jobs. I moved
the cursor off each canvas and compared the 512 × 512 RGB pixels from `garden shot`
before and after restart. Both matched their own saved bytes on each run.

| Drawing | SHA-256 of RGB pixels in row order |
|---|---|
| Cypress Bay | `d2f7662b5b5c2d2088975499d9bc04bf5a7924f6727e8fec2471cf1ec2dd4712` |
| Cypress Bay Copy | `3d2430f385530432dda9b815cd2a06433e6734579f8a08b3842fdabde7593969` |

With the VM stopped I also booted the same isolated disk via
`_build/garden boot -n dev-installed offscreen=1 mem=4096 network=0 service=0 buildport=0`.
Personal listed both drawings. Show Source read the saved pen.
Open reported **The saved program is unavailable** for the on-demand
original. A warm build cache still needs the preparation endpoint.
After a checkout boot I restored the build port and left networking off.
Both opened with no compiler jobs. Keep Offline failed without the font
origin and left both views open. The [drawing walkthrough](../../tests/home-drawings.py)
exercises the same asset check and can also run with a supplied origin.
