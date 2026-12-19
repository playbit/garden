# Native G program size, M5 Max

Sharing the WebGPU padding loop in G saved 11,056 B each in Home and
the compositor with the stock native compiler.

- [Dec 18, WebGPU batch encoding](../native-wgpu.md)

Sharing restores in frames larger than 16 bytes saved 26,432 B in QUIC, 14,544
in Sketch and 63,664 in Home. No change in RAM blocks.

- [Dec 18, native returns](../native-returns.md)
