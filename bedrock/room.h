/* bedrock/room.h: the machine's memory, asked before Bedrock promises more of it
 * (docs/m6.md 5, "How many cells"; docs/measurements/memory-room.md).
 *
 * Bedrock's mappings are larger than the machine: a cell's RAM, the Memory
 * objects' pool and the mappings of the large ones, and the block pool
 * are address space the host backs with a page when one is touched, and
 * Linux grants a mapping it cannot back. A later page fault can trigger
 * the kernel's out-of-memory handling before Bedrock can refuse the request.
 * So what would take memory later is refused here, while there is some.
 * room_has asks the kernel what is available now, takes off what Bedrock has
 * promised already and the host has not backed yet, and what it keeps
 * free (bedrock/room.c, ROOM_KEPT), and says whether the rest holds what is
 * asked. A cell's start, a unit of a cell's RAM at its first touch, a
 * step of a cell's capability table, a Memory object or Channel's creation and a
 * unit of the block pool ask (bedrock/main.c, start_memory; bedrock/cell.c,
 * ram_access and cell_cap_grow; bedrock/cap.c, object_create_memory;
 * bedrock/space.c, unit_room), and the answer no is SYS_E_FULL to the cell,
 * for a unit of RAM its refusal (bedrock/cell.c, ram_refuse), or for a unit
 * the eviction of a clean block's (bedrock/space.c, unit_take).
 *
 * Four sums count missing pages for Bedrock's own mappings, Memory objects
 * and the I/O pool, cell RAM past the first block, and sparse space units including
 * shadows. A sparse unit retains its charge until it is released. Its
 * zero pages stay holes until accessed. Linux may allocate shmem on a
 * read, including a read through a read-only window. Recount shared
 * memory with mincore, private memory through /proc/self/pagemap.
 *
 * A start is counted as what a cell that does little takes (bedrock/main.c,
 * BEDROCK_CELL_RAM). Its first block and boot state can take up to about
 * 2.2 MiB beyond that estimate. ROOM_KEPT reserves room
 * for this and starts in flight. */
#ifndef BEDROCK_ROOM_H
#define BEDROCK_ROOM_H

#include "bedrock/host.h"

/* Once, before the first question: the host's page size (AT_PAGESZ), and
 * /proc/meminfo, /proc/zoneinfo and /proc/self/pagemap opened (bedrock/main.c,
 * mount_proc). */
void room_init(uint64_t host_page);

/* A mapping of Bedrock's own, whole host pages, that the host backs as it is
 * touched and that Bedrock never gives a page of back: promised whole from
 * here on, what the host has not backed of it counted as owed. Bedrock's
 * static data is one, registered by room_init. */
void room_own(const uint8_t* at, uint64_t size, bool shared);

/* Missing backing in whole host pages: file residency for shmem shared
 * across tasks, exclusive page-table entries for Bedrock's private memory. */
uint64_t room_absent(const uint8_t* at, uint64_t size);

/* Bits for the resident shmem pages in one block, including pages a cell
 * alone has touched. A hole in the backing file reads as zeros. */
void room_present(const uint8_t* at, uint64_t size, uint64_t* present);

/* Under Bedrock's lock, admit up to bytes beyond the promised and kept room.
 * Return zero and record a refusal only if even least does not fit.
 * A fixed-size request uses room_has. A zero-byte request always fits. */
uint64_t room_up_to(uint64_t least, uint64_t bytes, enum room_use use);

/* What the machine holds now beside the promised and the kept, in bytes:
 * the initial estimate for pool and table sizing, then the estimate
 * including per-CPU free pages for the startup share. */
uint64_t room_now(void);
uint64_t room_boot_limit(void);

struct cell;
/* After unwinding a refused op, try to recover its requested bytes.
 * Can give up the lock. The caller must check the entire request again. */
void room_recover(struct cell* c, uint64_t bytes);

/* Unbacked blocks of cell RAM and the page tables promised for stack aliases.
 * Returned at cell exit, or at trim for the removed aliases. Under Bedrock's lock. */
void room_ram_promise(uint64_t bytes);
void room_ram_release(uint64_t bytes);

/* Among the reports at the end of a run, when anything was refused. */
void room_report(void);

#endif /* BEDROCK_ROOM_H */
