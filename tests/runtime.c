/* Exercise all three runtime exports before and after a child tries to
 * overwrite one. The child must fault and the parent must keep running. */
#include "cell/cell.h"

static void check_memory(void) {
    cell_assert((uintptr_t)memset - SYS_RUNTIME_IPA < SYS_PAGE_SIZE);
    cell_assert((uintptr_t)memcpy - SYS_RUNTIME_IPA < SYS_PAGE_SIZE);
    cell_assert((uintptr_t)memcmp - SYS_RUNTIME_IPA < SYS_PAGE_SIZE);
    uint8_t a[33], b[33];
    memset(a, 0x81, sizeof a);
    memcpy(b, a, sizeof b);
    cell_assert(!memcmp(a, b, sizeof a) && b[32] == 0x81);
    b[32]--;
    cell_assert(memcmp(a, b, sizeof a) > 0);
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        *(volatile uint32_t*)(uintptr_t)memset = 0;
        cell_exit(1);
    }
    check_memory();
    cell_assert(hcall(SYS_OP_RANDOM, SYS_RUNTIME_IPA, 1, 0, 0, 0, 0) == SYS_E_BOUNDS);
    int64_t child = cell_fork(1, NULL, 0, NULL, 0);
    cell_assert(child > 0);
    const struct sys_event* e = cell_event_wait();
    cell_assert(e->kind == SYS_EVENT_READY && e->endpoint == (uint64_t)child);
    cell_event_done();
    e = cell_event_wait();
    struct sys_ended end;
    cell_assert(e->kind == SYS_EVENT_ENDED && e->endpoint == (uint64_t)child);
    cell_assert(e->size == sizeof end);
    memcpy(&end, e->payload, sizeof end);
    cell_event_done();
    cell_assert(end.code == SYS_EXIT_FAULTED && end.flags == SYS_ENDED_READY);
    check_memory();
    static const char ok[] = "runtime: shared code intact after the writer faulted\n";
    cell_write(ok, sizeof ok - 1);
    cell_exit(0);
}
