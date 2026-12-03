/* Local KVR control Channels, docs/kvr.md "Local selection and AP handoff".
 * Garden integers are little endian. The data endpoint carries whole frames. */
#ifndef CELL_KVR_H
#define CELL_KVR_H
#include <stdint.h>

#define KVR_SELECT       1
#define KVR_PAIR         2
#define KVR_END          3
#define KVR_RETRY        4
#define KVR_PAIR_VERSION 2
/* One byte on the local pair endpoint. AP echoes it after a storage retry delay. */
#define KVR_STORAGE_RETRY 1

struct kvr_control {
    uint32_t kind, reserved;
    uint64_t generation;
};
struct kvr_select {
    struct kvr_control header;
    uint64_t           id[2];
};
struct kvr_pair {
    struct kvr_control header;             /* generation of this endpoint */
    uint64_t           account_generation; /* local Select generation admitted by AP */
    uint8_t            local[16], remote[16];
};
_Static_assert(sizeof(struct kvr_control) == 16, "End layout");
_Static_assert(sizeof(struct kvr_select) == 32, "Select layout");
_Static_assert(sizeof(struct kvr_pair) == 56, "Pair layout");
#endif
