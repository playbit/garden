#ifndef BEDROCK_PROGRAM_H
#define BEDROCK_PROGRAM_H
#include "bedrock/cell.h"

/* Enter and return with the Bedrock lock. Only verification drops it. */
bool program_verify(
    const struct program_binary* p, const uint8_t expected[32], const struct program_binary* old);

/* Test line only. The selection consumes the temporary Image holds. */
uint32_t program_boot_image(uint32_t memory, uint64_t size, const uint8_t digest[32], bool content);
uint32_t program_boot_select(const struct sys_program_row rows[], uint32_t count);

/* A successful lookup borrows a row until
 * cell_prepare takes its own reference. Refusal moves nothing. */
int64_t op_program_prepare(struct cell* c, const struct sys_slot* s);
int64_t program_lookup(struct cell* c, const struct sys_cell_spawn* a, struct program_binary* p);
void    program_acquire(uint32_t entry);
void    program_release(uint32_t object, uint32_t rights);
#endif
