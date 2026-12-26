/* bedrock/gpu.h: Bedrock's part of the GPU ring (docs/m7.md 3; cell/gpu.h): it makes
 * the ring, a Memory object, checks that the host keeps it where it is,
 * tells vzrun where that is on the ring port, and before it executes
 * itself has vzrun let go of it. Bedrock writes nothing in the ring, and reads
 * it only in gpu_ring_idle: the cell that holds it and vzrun do. */
#ifndef BEDROCK_GPU_H
#define BEDROCK_GPU_H

#include <stdbool.h>
#include <stdint.h>

/* The panel's local GPU process uses a socket and a dma-buf in
 * place of the VM ports and physical addresses. Set before vm_init. */
extern bool gpu_local;
extern bool gpu_kms;
int64_t     gpu_local_port(void);

/* The ring: a Memory object of GPU_RING_SIZE, its pages present, each of
 * its pieces one huge page of the host's by the host's own account
 * (/proc/self/pagemap and /proc/kpageflags), and the ring port open. The
 * object's index. Terminates Bedrock with a message when a piece is not a huge
 * page, since vzrun maps a piece by one address, when the host does not
 * say, or when there is no ring port. host_page is the host's page size,
 * AT_PAGESZ. Once, under the lock, at boot. */
uint32_t gpu_ring_create(uint64_t host_page);
/* Writes GPU_RING_SETUP on the ring port. After gpu_ring_create, once. */
void gpu_ring_announce(void);
/* Whether the host has answered every frame of the cell's and the cell has
 * taken every answer: a simulated run's clock waits for it (bedrock/sim.c).
 * Reads the ring's indices and the service's idle word and nothing else. */
bool gpu_ring_idle(void);
/* Whether this life of Bedrock made the ring. vzrun maps its memory and may
 * write there until it has let go of it, so the next life, whose pool is
 * on the same memory, comes only after gpu_ring_release. */
int gpu_ring_made(void);
/* Before Bedrock executes itself: GPU_RING_RELEASE on the ring port, and a wait
 * of two seconds at most for vzrun's GPU_RING_RELEASED, saying how
 * long it took. true when it came: vzrun has ended the ring's streams and
 * touches its pages no more. false, with a line, when it did not, or the
 * port failed: the ring may still be vzrun's, and Bedrock must not execute
 * itself. Once, after gpu_ring_announce; the cells may still run. */
bool gpu_ring_release(void);

#endif /* BEDROCK_GPU_H */
