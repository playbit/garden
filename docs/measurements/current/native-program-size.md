# Native G program size, M5 Max

Assigning a whole record behind its old slices changed 53 of 353 programs
by −160 B in all. `sys.fs` lost 96 B and Home 16 B.

- [Dec 27, replacing whole records with slices](../native-record-replacement.md#the-size)

Releasing temporaries at the end of their statement added 0.1% to 327
programs, 1,280 B to Home and 2,000 B to `sys.fs`.

- [Dec 27, results left where they lie](../native-results.md#size-and-compile-time)

A faster loop for the slices of copied elements added 1,104 B each to Home
and Home drawings and 752 B to `sys.ap`. With a change to its resolver,
`sys.fs` grew by 1,552 B.

- [Dec 27, copies of buffers whose elements keep slices](../native-slice-copies.md#code-size)

Four changes to copies, mostly small ones without a call, added 24,448 B
to Home, 29,280 B to Home drawings, 3,648 B to `sys.ap` and 21,152 B to
`sys.fs`, 1 to 2%.

- [Dec 27, faster copies](../native-project-open.md#code-size)

Stacks claimed by live values took 0.2% off 326 programs. Home lost 68,932 B
and `sys.ap` 174,240 B. Programs built through the C path grew by 2.5%.

- [Dec 27, stacks claimed by live values](../live-data-stacks.md#size)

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
