/* sv/room.h: the machine's memory, asked before sv promises more of it
 * (docs/m6.md 5, "How many cells"; docs/measurements/memory-room.md).
 *
 * sv's mappings are larger than the machine: a cell's RAM, the Memory pool
 * and the block pool are address space the host backs with a page when
 * one is touched, and Linux grants a mapping it cannot back. A touch that
 * finds no page is not an error sv could return: with sv the one process
 * it is the kernel's panic ("Out of memory and no killable processes").
 * So what would take memory later is refused here, while there is some.
 * room_has asks the kernel what is available now, takes off what sv has
 * promised already and the host has not backed yet, and what it keeps
 * free (sv/room.c, ROOM_KEPT), and says whether the rest holds what is
 * asked. A cell's start, a Memory object's creation and a unit of the
 * block pool ask (sv/main.c, start_memory; sv/cap.c, object_create_memory;
 * sv/space.c, unit_free), and the answer no is SYS_E_FULL to the cell, or
 * for a unit the eviction of a clean block's (sv/space.c, unit_take).
 *
 * What is promised and not backed sv does not keep a count of: it asks
 * the host which pages it has given (/proc/self/pagemap, room_absent),
 * since the pages come when a cell touches them, which sv is not told of.
 *
 * It is a check before the use, not a reservation: the memory is taken
 * when a page is touched, and for a cell's own RAM nothing is promised
 * by the byte. A start is counted as what a cell that does little takes
 * (sv/main.c, SV_CELL_RAM), and what a cell touches of its 1 GiB past
 * that is in no sum here until it is touched: what sv keeps free is what
 * there is for it, and cells that together touch more end the run as
 * before (tests/swell); one cell whose data stacks run away takes up to
 * its 1 GiB before its pool is empty, half of the usual 2 GiB machine,
 * and two of them end it. Closing that is a cell's RAM committed and
 * grown by an op that sv refuses when the machine has no room, the
 * change after the one that made RAM 1 GiB; not built. The same holds for
 * a small unit of the block pool, block 0 of a space: it is asked for
 * the pages of its block that are not zero, and a page a cell writes
 * into it later the host backs at the fault (sv/space.c, unit_free).
 * Only a space's own unit for its block 0 is written to; its shadows and
 * old revisions are copies whose pages were asked for. So that is up to
 * 2 MiB a space beside what was asked, 1 GiB over the pool's 512 small
 * units, whichever cells write them. Promising a small unit's pages as
 * they would be for a cell's RAM closes it too; not built. */
#ifndef SV_ROOM_H
#define SV_ROOM_H

#include <stdint.h>

/* What the room was asked for: the counts of the report. */
enum room_use {
    ROOM_CELL,   /* a cell's start */
    ROOM_MEMORY, /* a Memory object */
    ROOM_UNIT,   /* a unit of the block pool, for a block or a shadow */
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
void room_own(const uint8_t* at, uint64_t size);

/* The bytes of [at, at + size) that the host has given no page of sv's
 * own for: what a write to every page of it would take from the machine.
 * at and size are whole host pages. */
uint64_t room_absent(const uint8_t* at, uint64_t size);

/* The host's page size, from room_init. */
uint64_t room_page(void);

/* A bit in present (bit i % 64 of word i / 64) for each host page i of
 * [at, at + size) that the host has a page or a swap entry for: the pages
 * that may hold something other than zeros, since a private anonymous
 * page the host has neither for reads as zero. at and size are whole host
 * pages, size at most SYS_BLOCK_SIZE; present has room for a block's host
 * pages. */
void room_present(const uint8_t* at, uint64_t size, uint64_t* present);

/* Does the machine hold bytes more, beside what sv has promised and what
 * it keeps free? 1, or 0, counted under use for the report. Nothing is
 * asked of the host for bytes 0, which is always held. Under sv's lock. */
int room_has(uint64_t bytes, enum room_use use);

/* What the machine holds now beside the promised and the kept, in bytes:
 * what room_has compares with, for the line at startup. */
uint64_t room_now(void);

/* Among the reports at the end of a run, when anything was refused. */
void room_report(void);

#endif /* SV_ROOM_H */
