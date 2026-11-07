/* sv/store.h: the store, sv's own layout on a block device. docs/store.md is
 * the format and the contract; docs/m2.md 2 and 3 are the reasons. */
#ifndef SV_STORE_H
#define SV_STORE_H

#include <stdint.h>

/* The format's numbers (docs/store.md). No cell sees them. */
#define STORE_VERSION     1
#define STORE_SPACES_MAX  256  /* space entries in a table slot */
#define STORE_BLOCKS_MAX  4096 /* block entries in a table slot: 8 GiB of blocks */
#define STORE_EXTENTS_MAX 8192 /* revision extents: a current and a parent for every block */

/* Opens the device at path read-write, checks the SHA-256 instructions are
 * there (hwcap: AT_HWCAP from the auxiliary vector), formats an all-zero
 * device, and loads the newest table that verifies. Prints what it found.
 * Any failure is fatal: the Garden image always has a store. */
void store_open(const char* path, uint64_t hwcap);

#endif /* SV_STORE_H */
