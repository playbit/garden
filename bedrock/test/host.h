/* What a test sets of the model host (bedrock/test/host.c). */
#ifndef BEDROCK_TEST_HOST_H
#define BEDROCK_TEST_HOST_H

#include <stdbool.h>
#include <stdint.h>

/* Drop what the core prints, but for its last line, which
 * host_exit_group shows: the message of a failed check of the core's.
 * host_failed, when set, is called there to say where the test was. */
extern bool host_quiet;
extern void (*host_failed)(void);
/* Optional observer of diagnostic fragments, also while host_quiet. */
extern void (*host_printed)(const char*);
/* Refuse the refusable call this many calls from now, as a host short of
 * memory would; 0 refuses none. host_refused counts one such call. */
extern uint32_t host_refuse;
/* Request one recovery at a restartable memory check. */
extern bool host_pressure;
bool        host_refused(void);
/* Called once, at the next request for the store's own memory, where a
 * host short of it would reclaim (bedrock/room.c, room_check). */
extern void (*host_store_short)(void);
/* Called wherever the core asks whether it holds the lock, which is at
 * every change of a table or a queue: where a test has the other cells'
 * tasks write the memory they share with Bedrock. NULL for none. */
extern void (*host_between)(void);

/* Observe an extent reservation and its return to the host. */
extern void (*host_extent)(uint8_t* mapping, uint64_t size, bool added);

/* A scheduling point after the core gives up the Bedrock lock. */
extern void (*host_unlocked)(void);

#endif /* BEDROCK_TEST_HOST_H */
