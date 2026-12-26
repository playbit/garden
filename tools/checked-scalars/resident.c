/* The measurement image only. cell_finish holds the lock after reaping
 * the task and still holds its binary and RAM. Count the backing pages
 * with Bedrock's mincore helper before either can be released. */
#include "bedrock/bedrock.h"

void __real_cell_caps_end(struct cell* c);

static uint64_t resident(const uint8_t* base, uint64_t bytes) {
    return bytes - room_shared_absent(base, bytes);
}

void __wrap_cell_caps_end(struct cell* c) {
    /* This workload fits in the first extent. The boot mapping at its
     * end is separate. Stack aliases already count in their backing. */
    uint64_t size = ((uint64_t)c->ram_blocks + SYS_RAM_START_LEAST) * SYS_BLOCK_SIZE;
    if (size > SYS_BOOT_BLOCK_IPA - SYS_CELL_RAM_IPA || c->ram_shared > size)
        bedrock_die("resident probe: cell RAM outside first extent");
    uint64_t own = resident(c->ram + c->ram_shared, size - c->ram_shared);
    own += resident(cell_ram_at(c, SYS_STACK_BOTTOM), SYS_BOOT_END - SYS_STACK_BOTTOM);
    uint64_t shared = resident(c->ram, c->ram_shared);
    print_str(BEDROCK_STDERR, "resident slot ");
    print_u64(BEDROCK_STDERR, c->index);
    print_str(BEDROCK_STDERR, " private ");
    print_u64(BEDROCK_STDERR, own);
    print_str(BEDROCK_STDERR, " shared ");
    print_u64(BEDROCK_STDERR, shared);
    print_str(BEDROCK_STDERR, " binary ");
    print_u64(BEDROCK_STDERR, c->binary_object);
    print_str(BEDROCK_STDERR, " bytes ");
    print_u64(BEDROCK_STDERR, c->binary_size);
    print_str(BEDROCK_STDERR, "\n");
    __real_cell_caps_end(c);
}
