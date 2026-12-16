/* bedrock/inspect.h: the inspector's records (docs/m6.md 6): what INSTANCE_INSPECT writes
 * into the asking cell's buffer about Bedrock's tables. Each writes as many
 * whole records as fit and returns their count, or SYS_E_INVALID when the
 * buffer holds none or the question names no cell's table. Under the lock,
 * so the records of one call are of one moment. A record costs what it
 * says: none walks the cells or another cell's table, so what bounds a
 * call is its buffer, and for the spaces one walk of the object table,
 * however many cells run. */
#ifndef BEDROCK_INSPECT_H
#define BEDROCK_INSPECT_H

#include <stdbool.h>
#include <stdint.h>

/* A struct sys_inspect_cell per slot in use with an index of start or
 * above, in the order of the indices; 0 when there is none. */
int64_t inspect_cells(uint64_t start, uint8_t* dst, uint64_t size);
/* A struct sys_inspect_cap per capability of cell index in a slot of
 * start or above, in the order of the slots; 0 when there is none. */
int64_t inspect_caps(uint64_t index, uint64_t start, uint8_t* dst, uint64_t size);
/* A struct sys_inspect_space per space in the store with an index of
 * start or above, in the order of the indices, a record given back
 * passed; 0 when there is none. */
int64_t inspect_spaces(uint64_t start, uint8_t* dst, uint64_t size, bool raw);
/* A struct sys_inspect_display, then the rows of the rectangle of the
 * frame presented last: every row or none, and their count. SYS_E_FULL
 * when they do not fit. */
int64_t inspect_display(uint64_t rectangle, uint8_t* dst, uint64_t size);

#endif /* BEDROCK_INSPECT_H */
