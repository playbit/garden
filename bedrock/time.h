/* bedrock/time.h: the wall clock's source on a host that keeps the time for us
 * (docs/time.md). The wall clock is the kernel's CLOCK_REALTIME on every
 * host (bedrock_wall_ns in bedrock/main.c). On hardware the kernel's own RTC driver
 * sets it and nothing here runs. In a VM nothing sets it and it stops
 * while the VM does, so vzrun, which has the Mac's clock, is asked for the
 * time over a port of the console device, the time port, and the kernel's
 * clock is stepped to what it says. The Mac's time zone comes the same
 * way. bedrock/time.c and its two calls in bedrock/main.c are all of Bedrock that exists
 * because Garden runs in a VM; the zone it holds is served on every host. */
#ifndef BEDROCK_TIME_H
#define BEDROCK_TIME_H

#include <stdint.h>

#include "cell/sys.h"

/* What the host writes on the time port, /dev/vport<n>p4: its clock and
 * its time zone when it wrote. An answer carries the 8 bytes Bedrock asked
 * with; a notice, which the host sends unasked when its clock may have
 * moved against ours (it woke, its clock or zone was set, a minute
 * passed), carries 0, and Bedrock asks. Little-endian, as both sides are. */
struct time_record {
    uint64_t wall_ns;      /* the host's clock, ns since 1970-01-01 UTC */
    uint64_t asked;        /* the ask this answers, or 0 for a notice */
    int32_t  utc_offset_s; /* seconds east of UTC in force at wall_ns */
    uint32_t reserved;     /* 0 */
    char     zone[40];     /* the IANA name, NUL-terminated and padded */
    uint64_t uptime_ns;    /* host monotonic clock, shared with pointer samples */
};
_Static_assert(sizeof(struct time_record) == 72, "the time port's record is 72 bytes");
_Static_assert(
    sizeof(((struct time_record*)0)->zone) == sizeof(((struct sys_zone*)0)->name),
    "a record's zone name is a struct sys_zone's");

/* time=host on Bedrock's line: opens the time port, asks, and steps the
 * kernel's clock to the answer before it returns, so that no cell reads a
 * clock nobody set; then the port joins the main thread's wait. Ends Bedrock
 * with a message when there is no port or no answer within a second.
 * Under the lock. */
void time_open(void);
/* A descriptor of the main thread's wait is readable: the port's records
 * are taken. 1 when fd was the time port's, else 0. */
int time_readable(int64_t fd);
/* Host uptime in the guest's monotonic clock. Main thread only. */
uint64_t time_from_host(uint64_t uptime_ns);
/* The zone the host last said, UTC before it said any. Under the lock. */
void time_zone(struct sys_zone* out);

#endif /* BEDROCK_TIME_H */
