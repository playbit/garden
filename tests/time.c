/* tests/time.c: the wall clock and the time zone (docs/time.md), once a
 * second for twelve seconds: the clock as nanoseconds since 1970, as a
 * date in UTC, and as the time of day where the person is, with the
 * zone's offset and name. A line more when the wall clock moved against
 * the monotonic clock by a millisecond or more since the line before: a
 * step, which the time source makes when the clock was wrong. Run with
 * pause=5, which stops the VM for five seconds, the clock is behind by
 * them when the VM runs again and steps forward by them within the second.
 */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof(s) - 1)

static void put_u64(uint64_t v) {
    char     buf[20];
    uint32_t n = sizeof buf;
    do {
        buf[--n] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + n, sizeof buf - n);
}

static void put_u2(uint64_t v) {
    char two[2] = { (char)('0' + v / 10 % 10), (char)('0' + v % 10) };
    cell_write(two, 2);
}

/* Seconds since 1970 as a time of day. */
static void put_clock(uint64_t s) {
    put_u2(s / 3600 % 24);
    SAY(":");
    put_u2(s / 60 % 60);
    SAY(":");
    put_u2(s % 60);
}

/* Seconds since 1970 as a civil date (Howard Hinnant's days_to_civil). */
static void put_date(uint64_t s) {
    uint64_t z = s / 86400 + 719468;
    uint64_t era = z / 146097;
    uint64_t doe = z - era * 146097;
    uint64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    uint64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    uint64_t mp = (5 * doy + 2) / 153;
    uint64_t m = mp < 10 ? mp + 3 : mp - 9;
    put_u64(yoe + era * 400 + (m <= 2 ? 1 : 0));
    SAY("-");
    put_u2(m);
    SAY("-");
    put_u2(doy - (153 * mp + 2) / 5 + 1);
}

static void put_line(uint64_t wall_ns, const struct sys_zone* zone) {
    uint64_t s = wall_ns / 1000000000u;
    uint64_t local = (uint64_t)((int64_t)s + zone->utc_offset_s);
    uint64_t off = (uint64_t)(zone->utc_offset_s < 0 ? -zone->utc_offset_s : zone->utc_offset_s);
    SAY("time ");
    put_u64(wall_ns);
    SAY(": ");
    put_date(s);
    SAY(" ");
    put_clock(s);
    SAY(" UTC, ");
    put_clock(local);
    if (zone->utc_offset_s < 0) {
        SAY(" -");
    } else {
        SAY(" +");
    }
    put_u2(off / 3600);
    SAY(":");
    put_u2(off / 60 % 60);
    SAY(" ");
    uint64_t n = 0;
    while (n < sizeof zone->name && zone->name[n] != 0) {
        n++;
    }
    cell_write(zone->name, n);
    SAY("\n");
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    struct sys_zone zone;
    uint64_t        wall = cell_time_zone(&zone);
    uint64_t        mono = (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
    put_line(wall, &zone);
    for (uint32_t i = 1; i < 12; i++) {
        uint64_t until = cell_ticks() + cell_ticks_per_second();
        while (cell_ticks() < until) {}
        uint64_t wall1 = cell_time_zone(&zone);
        uint64_t mono1 = (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
        int64_t  step_ms = ((int64_t)(wall1 - wall) - (int64_t)(mono1 - mono)) / 1000000;
        if (step_ms != 0) {
            if (step_ms < 0) {
                SAY("time: the wall clock stepped -");
            } else {
                SAY("time: the wall clock stepped +");
            }
            put_u64((uint64_t)(step_ms < 0 ? -step_ms : step_ms));
            SAY(" ms\n");
        }
        put_line(wall1, &zone);
        wall = wall1;
        mono = mono1;
    }
    cell_exit(0);
}
