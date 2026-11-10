/* sv/gpu.h: sv's part of the GPU ring (docs/m7.md 3; cell/gpu.h): it makes
 * the ring, a Memory object, checks that the host keeps it where it is, and
 * tells vzrun where that is. sv reads and writes nothing in the ring after
 * that: the cell that holds it and vzrun do. Under sv's lock, at boot. */
#ifndef SV_GPU_H
#define SV_GPU_H

#include <stdint.h>

/* The ring: a Memory object of GPU_RING_SIZE, its pages present, each of
 * its pieces one huge page of the host's by the host's own account
 * (/proc/self/pagemap and /proc/kpageflags). The object's index. Terminates sv with a message
 * when a piece is not a huge page, since vzrun maps a piece by one
 * address, or when the host does not say. host_page is the host's page
 * size, AT_PAGESZ. Once. */
uint32_t gpu_ring_create(uint64_t host_page);
/* Writes the setup record on the GPU port, which is bound: the first bytes
 * vzrun reads there. After gpu_ring_create, once. */
void gpu_ring_announce(void);
/* Whether this life of sv made the ring. vzrun maps its memory for the
 * VM's life and may write there at any time, so sv does not execute
 * itself after it: the next life's pool would be under that mapping. */
int gpu_ring_made(void);

#endif /* SV_GPU_H */
