/* lib/civil.h: a day as a date of the civil calendar, the proleptic
 * Gregorian, by Howard Hinnant's civil_from_days ("chrono-Compatible
 * Low-Level Date Algorithms"): what every program that prints a date
 * shares, the warning of a development start in the runtime lang/croot.c
 * emits, tests/time, tests/kvt and the log of lang's source graph
 * (lang/graph.c). Freestanding, no I/O. Tier A. */
#ifndef LIB_CIVIL_H
#define LIB_CIVIL_H

#include <stdint.h>

struct civil {
    int64_t  year;
    uint32_t month; /* 1 to 12 */
    uint32_t day;   /* 1 to 31 */
};

/* The date of the day that is days after 1970-01-01, or before it. */
struct civil civil_from_days(int64_t days);

#endif /* LIB_CIVIL_H */
