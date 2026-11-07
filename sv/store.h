/* sv/store.h: the store, sv's own layout on a block device (docs/m2.md 2).
 * M2 step 1: open the device and know its size; the layout is the next step.
 */
#ifndef SV_STORE_H
#define SV_STORE_H

/* Opens the device at path read-write and prints its size. Any failure is
 * fatal: the Garden image always has a store. */
void store_open(const char* path);

#endif /* SV_STORE_H */
