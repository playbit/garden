// tools/vzrun/dawn.h: what Swift calls of tools/vzrun/dawn.cc, Dawn inside
// vzrun (docs/m7.md 2).
#ifndef VZRUN_DAWN_H
#define VZRUN_DAWN_H

#ifdef __cplusplus
extern "C" {
#endif

// Makes a Dawn instance on Metal, or on the Null backend when null_backend
// is nonzero, puts a wire server over it and drives it with Dawn's own wire
// client through two buffers: adapter and device, a shader compiled from
// WGSL, a compute pass over a million numbers, the result read back. Prints
// what it did and how long it took. With trace_path, the bytes sent to the
// server are written there, each flush after its length. 0 when all of it
// worked.
int garden_dawn_selftest(int null_backend, const char* trace_path);

// Between the two files of the self-test, not for Swift: the client's half,
// given the instance the wire reserved and a function that turns both
// sides once (0 when a side refused the other's bytes). 1 when it worked.
struct WGPUInstanceImpl;
int garden_dawn_client_test(
    struct WGPUInstanceImpl* instance, int (*pump)(void*), void* ctx, int null_backend);

#ifdef __cplusplus
}
#endif

#endif
