/* sv/inspect.h: the inspector's records (docs/m6.md 6): what INSPECT writes
 * into the asking cell's buffer about sv's tables. Each writes as many
 * whole records as fit and returns their count, or SYS_E_INVALID when the
 * buffer holds none or the question names no cell. Under the lock, so a
 * snapshot is consistent. */
#ifndef SV_INSPECT_H
#define SV_INSPECT_H

#include <stdint.h>

/* A struct sys_inspect_cell per slot in use. */
int64_t inspect_cells(uint8_t* dst, uint64_t size);
/* A struct sys_inspect_cap per capability of cell index. */
int64_t inspect_caps(uint64_t index, uint8_t* dst, uint64_t size);
/* A struct sys_inspect_space per space in the store. */
int64_t inspect_spaces(uint8_t* dst, uint64_t size);
/* A struct sys_inspect_display, then the rows of the rectangle of the
 * frame presented last: every row or none, and their count. SYS_E_FULL
 * when they do not fit. */
int64_t inspect_display(uint64_t rectangle, uint8_t* dst, uint64_t size);

#endif /* SV_INSPECT_H */
