#ifndef BEDROCK_PROGRAM_H
#define BEDROCK_PROGRAM_H
#include "bedrock/cell.h"

/* All calls hold the Bedrock lock. A successful lookup borrows a row until
 * cell_prepare takes its own reference. Refusal moves nothing. */
int64_t op_program_prepare(struct cell* c, const struct sys_slot* s);
int64_t program_lookup(struct cell* c, const struct sys_cell_spawn* a, struct program_binary* p);
void    program_acquire(uint32_t entry);
void    program_release(uint32_t object, uint32_t rights);
#endif
