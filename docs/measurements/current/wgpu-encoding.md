# WebGPU command encoding, M5 Max Garden VM

Native G encoded 50.68 million render commands, 41.23 million submits or
11.80 million shader-module commands per second in memory. The C backend
encoded 211.39, 110.26 and 34.38 million per second respectively.
These rates exclude GPU work and [transfers](gpu-transfers.md).

- [Dec 18, shared padding](../native-wgpu.md#command-encoding)
