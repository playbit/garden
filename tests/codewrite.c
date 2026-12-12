/* tests/codewrite: the deliberate store into a cell's own code (cell/sys.h,
 * SYS_BINARY_SHARED). Started from the run's line, its binary's object has
 * no writer, so Bedrock maps the binary's .text and .rodata into the cell read
 * and execute only, straight from the object, and its own view of them
 * read-only. The cell asks Bedrock to write random bytes over its first page,
 * which Bedrock refuses with SYS_E_BOUNDS; writes random bytes into its .bss,
 * which Bedrock does; prints lines whose bytes Bedrock reads from .rodata; then
 * stores into its first word, _start's branch. That store is a permission fault no
 * grant resolves: a fault record with FAR 0x40000000 and the run's end, as
 * for tests/fault. Expect "refused a store to" and "fault: data abort".
 * On a host whose instruction cache is not PIPT Bedrock shares no binary
 * (bedrock/task_mem.c, vm_code_shareable), and this test says so and exits 1. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)

static uint8_t noise[16];

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    int64_t r = hcall(SYS_OP_RANDOM, SYS_CELL_RAM_IPA, sizeof noise, 0, 0, 0, 0);
    if (r != SYS_E_BOUNDS) {
        SAY("codewrite: Bedrock wrote into the binary's first page: it is not shared\n");
        cell_exit(1);
    }
    if (hcall(SYS_OP_RANDOM, (uint64_t)(uintptr_t)noise, sizeof noise, 0, 0, 0, 0) != 0) {
        SAY("codewrite: Bedrock refused to write into .bss\n");
        cell_exit(1);
    }
    SAY("codewrite: Bedrock refused to write into the code; now storing into it\n");
    *(volatile uint32_t*)(uintptr_t)SYS_CELL_ENTRY_IPA = 0xd503201f; /* NOP, Arm ARM C6.2 */
    SAY("codewrite: not reached\n");
    cell_exit(1);
}
