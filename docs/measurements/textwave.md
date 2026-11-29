# 2026-11-28, animated Inter text, shaping and drawing a frame

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages, Garden's Linux
7.3.3 guest with 4 KiB pages, four vCPUs and 2048 MiB under
Virtualization.framework, nesting off. The app drew with Dawn on Metal
into a 1280 × 800 BGRA8 texture.

Three consecutive incognito boots ran the [offscreen recipe](../running.md#animated-variable-text).
Each specimen shapes 84 spans per frame. Each size gets eight warmup
frames and a queue drain. The cell then times 120 evenly spaced phases
of the six-second cycle with the guest counter. Each timed frame draws
all glyph quads in one instanced draw and waits for submitted work to
complete before starting the next frame. The CPU column includes
shaping, looking up outlines and placing the quads. The completed-frame
columns include that CPU time, uploads, encoding, submission and the
queue round trip. Readbacks, display presents and PNG writes run afterward.

| Specimens | Glyph quads per frame | Mean CPU, ms (boots 1 / 2 / 3) | Mean completed frame, ms | Slowest completed frame, ms |
| ---: | ---: | ---: | --- | --- |
| 1 | 348 | 1.10 / 1.10 / 1.10 | 2.17 / 2.03 / 2.11 | 2.94 / 2.37 / 2.40 |
| 16 | 5,568 | 18.06 / 17.51 / 17.49 | 22.59 / 21.68 / 21.58 | 30.51 / 27.26 / 27.47 |

The original startup timer included pending renderer setup as well as
preparing and uploading the atlas. Together they took 15–16 ms once per
boot. On this machine the single specimen fit in
a 60 Hz frame period on every measured phase. In the dense sheet, CPU
shaping and placement alone exceeded 16.67 ms on average. Window
presentation follows the display tick and has its own pacing.

On November 29, three more boots on the same machine drained the GPU
queue before starting the atlas timer. Preparing 65 weight instances and
uploading their 652,288 bytes took 9, 9 and 8 ms through queue completion.
