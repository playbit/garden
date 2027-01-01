/* What the replica explorer and one device share (docs/sim.md, "Replicas").
 *
 * A device is a process that runs the C which lang emitted for
 * tests/sim/replica.g. Its store outlives it here, in memory that the
 * explorer shares with it: a log of commits, each one record put or dropped.
 * A commit with SYNC makes itself and all before it durable, as one store's
 * generations do (docs/store.md). So a power loss keeps the log up to some
 * commit from the last durable one on, and drops what was only staged. */
#ifndef TESTS_SIM_REPLICAS_H
#define TESTS_SIM_REPLICAS_H

#include <stdbool.h>
#include <stdint.h>

#define COMMITS_MAX  2048
#define ARENA_SIZE   (16u << 20)
#define ANSWER_MAX   (256u << 10)
#define INCOMING_MAX (256u << 10)

struct commit {
    uint8_t  key[32];
    uint32_t at, size; /* in the arena; size 0 drops the key */
};

struct disk {
    uint32_t      count, durable; /* commits */
    uint32_t      used;           /* of the arena */
    struct commit commit[COMMITS_MAX];
    uint8_t       arena[ARENA_SIZE];
};

/* One command as tests/sim/replica.g decodes it. */
struct command {
    int64_t op, a, b, c, number, len;
    uint8_t data[208];
};
_Static_assert(sizeof(struct command) == 256, "COMMAND in tests/sim/replica.g");

/* Exit codes of a device. Anything else is a fault. */
enum { EXIT_CUT = 90 };

struct device {
    struct disk    disk;
    struct command command;
    uint8_t        incoming[INCOMING_MAX];
    uint32_t       incoming_size;
    uint32_t       answer_size;
    char           answer[ANSWER_MAX];
    int64_t        time;   /* what walltime reads, in ns */
    uint64_t       random; /* the state of randombytes */
    uint64_t       writes; /* calls that change the store, over the device's life */
    uint64_t       cut;    /* the power goes before this one; 0 is never */
    uint64_t       refuse; /* this one answers refusal; 0 is none */
    int64_t        refusal;
    uint8_t        undropped[32]; /* the record that it was to drop, which is there still */
};

/* Runs the device until its pipe closes. asked and answered are one byte
 * per command each way. */
_Noreturn void device_run(struct device* d, int asked, int answered);

#endif
