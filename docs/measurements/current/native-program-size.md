# Native G program size, M5 Max

Capturing the last fixed value argument for correctness added 20,464 B
to Home and 22,528 B to Home drawings in native object text before
flat linking.

- [Dec 20, fixed value arguments](../native-value-arguments.md)

Sharing the WebGPU padding loop in G saved 11,056 B each in Home and
the compositor with the stock native compiler.

- [Dec 18, WebGPU batch encoding](../native-wgpu.md)

Sharing restores in frames larger than 16 bytes saved 26,432 B in QUIC,
14,512 B in Sketch and 66,448 B in Home. RAM block counts stayed fixed.
In 320 pairs Sketch's median time to the first visible canvas went from
40.83 to 39.99 ms. One additional candidate launch missed the deadline.

- [Dec 18, shared epilogues](../native-epilogues.md)
- [Dec 18, native returns](../native-returns.md)
