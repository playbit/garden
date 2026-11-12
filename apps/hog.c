/* apps/hog: a cell that takes Memory objects without end, and beside it
 * apps/neighbour, which must still get one (cell/sys.h, SYS_MEMORY_SHARE).
 * The hog creates objects of 4 MiB and keeps every handle until sv
 * refuses, then objects of 64 KiB, the pool's unit, until sv refuses those
 * too, so that nothing it may have is left; it says what it got and knocks
 * on the boot Channel. The neighbour answers whether its own MEM_CREATE
 * was served while the hog holds what it took. Then the hog drops every
 * handle and takes the same again: what it gave back is its to have. Its
 * exit code is 0 when the neighbour got its memory and the second taking
 * was the first's.
 *
 *   ./run.sh incognito=1 _build/apps/hog.bin _build/apps/neighbour.bin
 *
 * 4 MiB a piece first, so that the handles, at most SYS_CAP_SLOTS - 1,
 * are not what runs out before the memory does. */
#include "cell/cell.h"

#define PIECE (4 * 1024 * 1024)
#define CRUMB (64 * 1024)

static void put_str(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static int64_t  held[SYS_CAP_SLOTS];
static uint64_t held_count;

/* Objects of size until sv refuses or the handles are spent: how many,
 * each handle kept, and the refusal at *refusal. */
static uint64_t take(uint64_t size, uint64_t handles, int64_t* refusal) {
    uint64_t n = 0;
    *refusal = 0;
    while (n < handles) {
        int64_t r = cell_mem_create(size);
        if (r < 0) {
            *refusal = r;
            break;
        }
        held[held_count++] = r;
        n++;
    }
    return n;
}

/* Everything sv lets the cell have, said in a line; 1 when it ended in
 * SYS_E_FULL. */
static int take_all(uint64_t* pieces, uint64_t* crumbs) {
    int64_t r;
    *pieces = take(PIECE, SYS_CAP_SLOTS / 2, &r);
    *crumbs = r == SYS_E_FULL ? take(CRUMB, SYS_CAP_SLOTS / 4, &r) : 0;
    put_str("hog: ");
    put_u64(*pieces);
    put_str(" objects of 4 MiB and ");
    put_u64(*crumbs);
    put_str(" of 64 KiB, ");
    put_u64((*pieces * PIECE + *crumbs * CRUMB) / 1024);
    put_str(r == SYS_E_FULL ? " KiB, then SYS_E_FULL\n" : " KiB, then no refusal or another\n");
    return r == SYS_E_FULL;
}

void cell_main(const struct sys_boot_info* boot) {
    uint64_t pieces;
    uint64_t crumbs;
    if (!take_all(&pieces, &crumbs) || boot->boot_cap == 0) {
        cell_exit(1);
    }
    if (cell_msg_send((int64_t)boot->boot_cap, "go", 2, NULL, 0, 0) != 0) {
        put_str("hog: no neighbour to knock on\n");
        cell_exit(1);
    }
    const struct sys_event* e = cell_event_wait();
    int got = e->kind == SYS_EVENT_MESSAGE && e->size == 1 && e->payload[0] == 'y';
    cell_event_done();
    put_str(got ? "hog: the neighbour got its memory\n" : "hog: the neighbour was refused\n");
    for (uint64_t i = 0; i < held_count; i++) {
        if (cell_cap_drop(held[i]) != 0) {
            put_str("hog: a drop was refused\n");
            cell_exit(1);
        }
    }
    held_count = 0;
    uint64_t again;
    uint64_t again_crumbs;
    int      same = take_all(&again, &again_crumbs) && again == pieces && again_crumbs == crumbs;
    put_str(
        same ? "hog: dropped it all and took the same again\n"
             : "hog: what it dropped did not come back\n");
    cell_exit(got && same ? 0 : 1);
}
