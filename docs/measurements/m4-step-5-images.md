# 2026-11-07, M4 step 5, resources and images

`RESOURCE` messages, the hash check, the dedup and image nodes
(docs/m4.md 8 step 5).
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), memory display.
The
client's time is `cell_resource_put` whole: the Memory object created,
mapped, filled, hashed and sent; the compositor's is the hash of the
mapped object, first touch of its pages included.

| Run | Result |
|---|---|
| `apps/rects`, the 64 × 64 disc, 16 KiB | sent in 479 µs; mapped and hashed in 145 µs |
| `apps/rects`, the 512 × 512 gradient, 1 MiB | sent in 7,981 µs; mapped and hashed in 7,094 µs, the first touch of 256 pages (the hash itself is under 1 ms per MiB) |
| the same beside a second `apps/rects` | the second's disc, gradient and font `already held`; its gradient sent in 70,225 µs while the first's was being hashed |
| `compositor=0 frames=2 apps/compositor apps/rects` | frames 1 and 2 hash `a595d1d4f6dd2afa`; composites 2,939 and 2,882 µs for the first touch of each buffer, then 606 to 645 µs with the three images; 10 refusals, 3 resources |
| two `apps/rects`, frames 1 and 4 | `002ce3cdd9ef0328` (one tile), `2b81c474e20559c1` (both) |
| the refusals `apps/rects` earns now | the six of step 4, then a font where an image is wanted, a source rectangle outside the image, a hash that is not the bytes', a size that is not the image's |
| `apps/hello` | 28,945 ns per sync round trip, 31 ns per batched op (step 4: 29,270 and 31; `sv` unchanged by this step) |
