/* sv/room.h: the machine's memory, asked before sv promises more of it
 * (docs/m6.md 5, "How many cells"; docs/measurements/memory-room.md).
 *
 * sv's mappings are larger than the machine: a cell's RAM, the Memory
 * objects' pool and the mappings of the large ones, and the block pool
 * are address space the host backs with a page when one is touched, and
 * Linux grants a mapping it cannot back. A touch that
 * finds no page is not an error sv could return: with sv the one process
 * it is the kernel's panic ("Out of memory and no killable processes").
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
 * What is promised and not backed is three sums, each no less than what
 * is owed, since pages only come while a thing is held: sv's own
 * mappings (room_own), the Memory objects, by the pool's blocks that hold
 * one and by each large object (sv/cap.h, memory_owed), and the blocks of
 * cells' RAM past their first
 * two (room_ram_promise). A sum rises by what a new thing lacks and falls
 * by what a thing that goes lacked; and where the sums would say no, sv
 * asks the host which pages it has given (/proc/self/pagemap,
 * room_absent) and counts each again, skipping what an earlier count
 * found whole, since the pages come when a cell touches them, which sv is
 * not told of.
 *
 * What is promised by the block is promised whole: a cell's RAM past its
 * first two blocks, at its start for .bss and at its first touch for the
 * rest (cell/sys.h, SYS_CELL_RAM_SIZE), and charged to its slot's share
 * besides (sv/cell.h, cell_ram_share), so that a cell whose stacks run
 * away is refused at its share and the run goes on (tests/swell). Two
 * things a cell touches are asked for once and not by the page. A start
 * is counted as what a cell that does little takes (sv/main.c,
 * SV_CELL_RAM), and its first two blocks and its boot state are not
 * promised: in a slot from the eighth on they are on small pages, and a
 * cell may touch up to about 4.2 MiB there past its count; in the first
 * eight their three huge pages are within it. And a small unit of the
 * block pool, block 0 of a space, is asked for the pages of its block
 * that are not zero, and a page a cell writes into it later the host
 * backs at the fault (sv/space.c, unit_room); only a space's own unit for
 * its block 0 is written to, its shadows and old revisions being copies
 * whose pages were asked for, so that is up to 2 MiB a space beside what
 * was asked, 1 GiB over the pool's 512 small units, whichever cells write
 * them. What sv keeps free is what there is for those two. */
#ifndef SV_ROOM_H
#define SV_ROOM_H

#include <stdint.h>

/* What the room was asked for: the counts of the report. */
enum room_use {
    ROOM_CELL,   /* a cell's start */
    ROOM_MEMORY, /* a Memory object */
    ROOM_UNIT,   /* a unit of the block pool, for a block or a shadow */
    ROOM_RAM,    /* a unit of a cell's RAM at its first touch (sv/cell.c, ram_access) */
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

/* Blocks of a cell's RAM past its first two, promised whole when committed
 * (sv/cell.c, "A cell's RAM"); and at its end what they lacked then, read
 * before its pages go. Under sv's lock. */
void room_ram_promise(uint64_t bytes);
void room_ram_release(uint64_t bytes);

/* Among the reports at the end of a run, when anything was refused. */
void room_report(void);

#endif /* SV_ROOM_H */
