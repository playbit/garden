/* sv/room.h: the machine's memory, asked before sv promises more of it
 * (docs/m6.md 5, "How many cells"; docs/measurements/memory-room.md).
 *
 * sv's mappings are larger than the machine: a cell's RAM, the Memory
 * objects' pool and the mappings of the large ones, and the block pool
 * are address space the host backs with a page when one is touched, and
 * Linux grants a mapping it cannot back. A later page fault can trigger
 * the kernel's out-of-memory handling before sv can refuse the request.
 * So what would take memory later is refused here, while there is some.
 * room_has asks the kernel what is available now, takes off what sv has
 * promised already and the host has not backed yet, and what it keeps
 * free (sv/room.c, ROOM_KEPT), and says whether the rest holds what is
 * asked. A cell's start, a unit of a cell's RAM at its first touch, a
 * step of a cell's capability table, a Memory object's creation and a
 * unit of the block pool ask (sv/main.c, start_memory; sv/cell.c,
 * ram_access and cell_cap_grow; sv/cap.c, object_create_memory;
 * sv/space.c, unit_room), and the answer no is SYS_E_FULL to the cell,
 * for a unit of RAM its refusal (sv/cell.c, ram_refuse), or for a unit
 * the eviction of a clean block's (sv/space.c, unit_take).
 *
 * Four sums count missing pages for sv's own mappings, Memory objects,
 * cell RAM past the first two blocks, and sparse space units including
 * shadows. A sparse unit retains its charge until it is released. Its
 * zero pages stay holes until accessed. Linux may allocate shmem on a
 * read, including a read through a read-only window. Recount shared
 * memory with mincore, private memory through /proc/self/pagemap.
 *
 * A start is counted as what a cell that does little takes (sv/main.c,
 * SV_CELL_RAM). Its first two blocks and boot state can take up to about
 * 4.2 MiB beyond that estimate in later slots. ROOM_KEPT reserves room
 * for this and starts in flight. */
#ifndef SV_ROOM_H
#define SV_ROOM_H

#include <stdbool.h>
#include <stdint.h>

/* What the room was asked for: the counts of the report. */
enum room_use {
    ROOM_CELL,   /* a cell's start */
    ROOM_MEMORY, /* a Memory object */
    ROOM_UNIT,   /* a unit of the block pool, for a block or a shadow */
    ROOM_RAM,    /* a unit of a cell's RAM at its first touch (sv/cell.c, ram_access) */
    ROOM_STACK,  /* mapping metadata for a stack alias (sv/cell.c, stack_mapping) */
    ROOM_TABLE,  /* a step of a cell's capability table (sv/cell.c, cell_cap_grow) */
    ROOM_USES,
};

/* Once, before the first question: the host's page size (AT_PAGESZ), and
 * /proc/meminfo and /proc/self/pagemap opened, which is mounted (sv/main.c,
 * mount_proc). */
void room_init(uint64_t host_page);

/* A mapping of sv's own, whole host pages, that the host backs as it is
 * touched and that sv never gives a page of back: promised whole from
 * here on, what the host has not backed of it counted as owed. sv's
 * static data is one, registered by room_init. */
void room_own(const uint8_t* at, uint64_t size, bool shared);

/* Missing backing in whole host pages: file residency for shmem shared
 * across tasks, exclusive page-table entries for sv's private memory. */
uint64_t room_shared_absent(const uint8_t* at, uint64_t size);
uint64_t room_absent(const uint8_t* at, uint64_t size);

/* The host's page size, from room_init. */
uint64_t room_page(void);

/* Bits for the resident shmem pages in one block, including pages a cell
 * alone has touched. A hole in the backing file reads as zeros. */
void room_present(const uint8_t* at, uint64_t size, uint64_t* present);

/* Under sv's lock, admit up to bytes beyond the promised and kept room.
 * Return zero and record a refusal only if even least does not fit.
 * A fixed-size request uses room_has. A zero-byte request always fits. */
uint64_t room_up_to(uint64_t least, uint64_t bytes, enum room_use use);
int      room_has(uint64_t bytes, enum room_use use);

/* What the machine holds now beside the promised and the kept, in bytes:
 * what room_has compares with, for the line at startup. */
uint64_t room_now(void);

/* Unbacked blocks of cell RAM and the page tables promised for stack aliases.
 * Returned at cell exit, or at trim for the removed aliases. Under sv's lock. */
void room_ram_promise(uint64_t bytes);
void room_ram_release(uint64_t bytes);

/* Among the reports at the end of a run, when anything was refused. */
void room_report(void);

#endif /* SV_ROOM_H */
