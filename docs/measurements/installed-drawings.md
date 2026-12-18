# 2026-12-18, installed Home, time to Personal and compiler jobs

Apple M5 Max, macOS 27.2, 16 KiB host pages, Virtualization.framework,
four vCPUs, Linux 7.3.3 with 4 KiB pages and EL0 cells without nesting.
Each disposable profile used a sparse 1 TiB disk. The launcher stages
in a temporary VM and boots the installed desktop with 4 GiB of RAM.
The window was offscreen at 1280 × 800. Other builds ran on the Mac.
Base `8ea7a7cb` with the Home session opening Drawings.

## Startup

Run `gmake` then `python3 tests/dev-installed.py`. The test uses a private
copy of the runner and a temporary profile. Launch runs from invoking
`./run.sh dev installed offscreen=1` until the command returns after
confirmation. Personal runs from the same start until the first observed
**Your first drawing** in `garden tree`. That prompt requires an answer
from the filesystem. The first frame can show a cached index. The test
polls after the command returns, so these are upper bounds. Count
`cc-service: build ` records separately in the installer and desktop consoles.

| Profile and operation | Launch | Personal | Installer jobs | Desktop jobs |
|---|---:|---:|---:|---:|
| A, first install | 170.610 s | 170.618 s | 8 | 0 |
| A, restart 1 | 0.973 s | 0.981 s | — | 0 |
| A, restart 2 | 0.970 s | 0.978 s | — | 0 |
| A, restart 3 | 0.987 s | 0.995 s | — | 0 |
| B, first install | 148.408 s | 148.417 s | 8 | 0 |
| B, restart without checkout source or apps | 0.955 s | 0.966 s | — | 0 |
| C, first install | 163.030 s | 163.040 s | 8 | 0 |
| C, restart without checkout source or apps | 1.111 s | 1.121 s | — | 0 |

A used the launcher directly with an empty profile. The installer published
`disk.img` at 169.599 s. B and C used the test above with an existing
private key. On A the 976,820 byte `home.g.bin.files` child ran from the
retained selection. All three used the Home grant and the `sys.home` entry
namespace, so checkout and installed Home use the same thread keys.

An earlier experiment with the separate Drawings grant took 163.6–206.7 s
on three successful installations. Three other attempts under heavy load
hit the 120 s compiler limit on Home. Each left the profile without a
disk. Retrying after load fell worked with the same limit. The table
excludes that experiment. It also excludes a partial run in which the
test restored a different checkout image after a concurrent rebuild.
C restored its own runner's original image.

## Two saved programs

I followed [Try a private pen](../running.md#drawings-in-home) on A
with `network=0 service=0` and the local build port. Opening Personal
took zero jobs. New Drawing took 14.78 s including naming, waiting for
the canvas and two compiler jobs. Show Source and Save Draft needed
none. Try Privately added two. Keep as Copy added none.

The original used `sketch.window.main` at `0c4874a465a2` and radius 3.
The copy used the draft at `49bf4ab43e86` and radius 5. I closed both
views, halted and ran the installed launcher again. It returned in
0.987 s. I saw the listing at 0.998 s. Both reopened with zero compiler jobs. I moved the cursor
off each canvas and compared the 512 × 512 RGB pixels from `garden shot`
before and after restart. Both matched their own saved bytes.

| Drawing | SHA-256 of RGB pixels in row order |
|---|---|
| Cypress Bay | `d2f7662b5b5c2d2088975499d9bc04bf5a7924f6727e8fec2471cf1ec2dd4712` |
| Cypress Bay Copy | `3d2430f385530432dda9b815cd2a06433e6734579f8a08b3842fdabde7593969` |

With the VM stopped I also booted the same isolated disk via
`_build/garden boot -n dev-installed offscreen=1 mem=4096 network=0 service=0 buildport=0`.
Personal listed both drawings. Show Source read the saved pen. Open
reported **The saved program is unavailable** for the on-demand original.
A warm build cache still needs the preparation endpoint. After a checkout
boot I restored the build port and left networking off. Both opened with
no compiler jobs. Keep Offline failed without the font origin and left
both views open. The [drawing walkthrough](../../tests/home-drawings.py)
exercises the same asset check and can also run with a supplied origin.
