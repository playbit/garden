/* tests/uncommitted: what a cell does not commit is lost (docs/m2.md
 * acceptance 3). The heap holds one record. Each boot increments it and
 * commits with SYNC, then increments it again and exits without a commit:
 * the next boot's committed value is one more than the last, not two,
 * because the second increment never reached the store. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)

struct counter {
    uint64_t value;
};

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

void cell_main(const struct sys_boot_info* boot) {
    struct counter* c = cell_root();
    if (c == NULL) {
        c = cell_palloc(sizeof *c);
        cell_set_root(c);
    }
    c->value++;
    int64_t heap = (int64_t)boot->heap;
    cell_assert(cell_commit(&heap, 1, SYS_COMMIT_SYNC) > 0);
    SAY("uncommitted: committed ");
    put_u64(c->value);
    c->value++;
    SAY(", then ");
    put_u64(c->value);
    SAY(" without COMMIT\n");
}
