/* lib/civil.c: a day as a date of the civil calendar (lib/civil.h). The
 * days are counted in eras of 400 years, 146,097 days, from 0000-03-01, so
 * that a leap day is the last of its year; an era's day gives the year of
 * the era, its day and its month from March. Tier A. */
#include "lib/civil.h"

struct civil civil_from_days(int64_t days) {
    struct civil c;
    int64_t      z = days + 719468; /* the days from 0000-03-01 */
    int64_t      era = (z >= 0 ? z : z - 146096) / 146097;
    int64_t      doe = z - era * 146097;                                      /* 0 to 146096 */
    int64_t      yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365; /* 0 to 399 */
    int64_t      doy = doe - (365 * yoe + yoe / 4 - yoe / 100);               /* 0 to 365 */
    int64_t      mp = (5 * doy + 2) / 153; /* 0 to 11, March first */
    c.day = (uint32_t)(doy - (153 * mp + 2) / 5 + 1);
    c.month = (uint32_t)(mp < 10 ? mp + 3 : mp - 9);
    c.year = yoe + era * 400 + (c.month <= 2);
    return c;
}
