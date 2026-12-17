/* N6 test link only. Count the slots Bedrock is about to see at each
 * real doorbell, from Hello's first WRITE through its EXIT. This leaves
 * initialization and the C control's scheduler startup out of the count. */
#include "cell/cell.h"
#include "cell/task.h"

void __real_task_doorbell(void);

static uint32_t slots, bells, clocks, singles, batches;

/* EXIT does not return. Use the runtime's separate fault slot for the
 * report while that last submission is pending on the ordinary ring. */
static void report(void) {
    static char line[] =
        "ring slots 00000000 bells 00000000 clocks 00000000 singles 00000000 batches 00000000\n";
    uint32_t counts[] = { slots, bells, clocks, singles, batches };
    size_t   i = 0;
    for (size_t n = 0; n < sizeof counts / sizeof counts[0]; n++) {
        while (line[i] != '0')
            i++;
        i += 8;
        for (size_t j = 1; j <= 8; j++) {
            line[i - j] = (char)('0' + counts[n] % 10);
            counts[n] /= 10;
        }
        cell_assert(counts[n] == 0);
    }
    cell_assert(
        hcall_fault(SYS_OP_WRITE, (uintptr_t)line, sizeof line - 1, 0, 0, 0, 0) == sizeof line - 1);
}

void __wrap_task_doorbell(void) {
    volatile const struct sys_ring* ring = (const volatile struct sys_ring*)SYS_RING_IPA;
    uint32_t                        i = ring->tail, end = ring->head;
    if (!bells && ring->slots[i].op != SYS_OP_WRITE) {
        __real_task_doorbell();
        return;
    }
    bells++;
    uint32_t n = 0;
    while (i != end) {
        uint32_t op = ring->slots[i].op;
        slots++;
        if (op == SYS_OP_NOP)
            n++;
        if (op == SYS_OP_CLOCK)
            clocks++;
        if (op == SYS_OP_EXIT)
            report();
        i = i + 1 == SYS_RING_SLOT_COUNT ? 0 : i + 1;
    }
    if (n == 1 && clocks == 1)
        singles++;
    else if (n == 1000 && clocks == 3)
        batches++;
    else
        cell_assert(n == 0);
    __real_task_doorbell();
}
