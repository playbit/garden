/* sv/cell.h: one cell: its VM, RAM, ring, capabilities and state.
 * docs/m1.md 1.2 (lifecycle), 2.3 (WAIT) and 2.4 (scheduling). */
#ifndef SV_CELL_H
#define SV_CELL_H

#include <stdint.h>

#include "cell/sys.h"
#include "sv/cap.h"
#include "sv/vm.h"

enum cell_state {
    CELL_RUNNABLE, /* run it when its turn comes */
    CELL_WAITING,  /* inside WAIT: not run until a message completes the slot */
    CELL_DONE,     /* exited; exit_code says how; its thread makes the slot free */
    CELL_FREE,     /* no cell: the slot waits for a CELL_START (docs/m6.md 5) */
};

struct cell {
    uint32_t                  index;
    const char*               path; /* the image, for messages: argv's, or name below */
    char                      name[SYS_BOOT_PATH_MAX]; /* a CELL_START's name */
    enum cell_state           state;
    uint32_t                  stopping;   /* 1: CELL_STOP asked; the thread ends the cell */
    uint32_t                  client;     /* 1: a client of the compositor, told when it goes */
    uint32_t                  vm_made;    /* 1: the slot's VM, RAM and vCPU exist */
    uint32_t                  has_thread; /* 1: the slot's thread exists */
    struct vm                 vm;
    uint8_t*                  ram;          /* host view of the cell's RAM */
    volatile struct sys_ring* ring;         /* inside ram, at SYS_RING_IPA */
    uint32_t                  ring_tail;    /* sv's own tail; the cell may not write it */
    uint32_t                  cq_head;      /* sv's own CQ head; the cell may not write it */
    uint64_t                  exit_count;   /* vCPU exits of every kind */
    int64_t                   exit_code;    /* when CELL_DONE */
    struct cap_table          caps;         /* docs/m1.md 2.1 */
    uint32_t                  next_memslot; /* 0 is RAM; one per MEM_MAP */
    uint64_t                  window_next;  /* next free IPA in the window */
    uint32_t                  snapshot;     /* 1: its RAM is committed as a space when it exits */
    uint32_t tx_unflushed;      /* 1: a transaction of its without SYNC since the last flush */
    uint64_t committed_pending; /* the generation a COMMITTED event must carry; 0 for none */
    volatile uint32_t wake;     /* bumped under the lock when the cell becomes runnable; */
                                /* its thread sleeps on it in WAIT (docs/m3.md 2) */
    uint8_t  line[256];         /* its stdout up to the next newline: a line goes out whole */
    uint32_t line_len;
    uint64_t frame_pending;    /* the frame a FRAME event must name; 0 for none */
    uint64_t frame_pending_ns; /* when it was shown */
    /* REVISION events waiting (docs/kvr.md 2): one per snapshot handle,
     * the newest generation, in the order they first came; at most one
     * per capability, so the table never fills. */
    uint64_t revision_handle[SYS_CAP_SLOTS];
    uint64_t revision_generation[SYS_CAP_SLOTS];
    uint32_t revision_count;
    /* The Input's holder (docs/m5.md 3): the latest move not yet delivered,
     * and a queue of the rest, oldest first, dropped from the front when full. */
    struct sys_input input_move;
    uint8_t          input_move_pending;
    struct sys_input input_queue[SYS_INPUT_QUEUE];
    uint32_t         input_head; /* free-running: queued */
    uint32_t         input_tail; /* delivered or dropped */
    uint64_t         input_dropped;
    int64_t          tid;    /* its thread's id, for the scheduler */
    uint64_t display_ipa[2]; /* the Display's buffers in its window region; 0 until mapped */
    uint32_t display_memslot[2];
};

/* Creates the VM, loads the image, writes the boot state and readies the
 * vCPU at the entry point. Terminates sv with a message when it cannot. */
void cell_create(struct cell* c, uint32_t index, const char* path);
/* The same for a slot at run time (docs/m6.md 5), with the image's bytes:
 * the slot's VM made if it is not yet, its RAM zeroed and its vCPU reset
 * if it is, the image copied in, the cell's state fresh. The name is kept
 * in the cell. 0, or SYS_E_INVALID for an image that does not fit. */
int64_t cell_prepare(
    struct cell* c, uint32_t index, const uint8_t* image, uint64_t size, const char* name);
/* Wakes the slot's thread: a cell in WAIT or a free slot sees its state
 * again. Under the lock. */
void cell_wake(struct cell* c);

/* Writes the handle of the Channel endpoint the cell gets at boot into its
 * boot info (docs/m1.md 2.1, boot_cap). Before the cell runs. */
void cell_set_boot_cap(struct cell* c, int64_t handle);
/* The same for the handle of the cell's heap (docs/m2.md 1, heap). */
void cell_set_heap(struct cell* c, int64_t handle);
void cell_set_store(struct cell* c, int64_t handle);
void cell_set_sync(struct cell* c, int64_t handle); /* docs/kvr.md 5 */

/* Is [ipa, ipa + len) inside a cell's RAM? Overflow-safe. */
static inline int cell_in_ram(uint64_t ipa, uint64_t len) {
    if (ipa < SYS_CELL_RAM_IPA) {
        return 0;
    }
    uint64_t off = ipa - SYS_CELL_RAM_IPA;
    if (off > SYS_CELL_RAM_SIZE) {
        return 0;
    }
    return len <= SYS_CELL_RAM_SIZE - off;
}

/* The host address of an IPA cell_in_ram accepted. */
static inline uint8_t* cell_ram_at(struct cell* c, uint64_t ipa) {
    return c->ram + (ipa - SYS_CELL_RAM_IPA);
}

/* Starts the cell's host thread (docs/m3.md 1), which runs the cell until
 * it exits: KVM_RUN outside the lock, every exit served under it, a WAIT a
 * futex sleep. A fault or a protocol error prints the record and
 * terminates sv. Called under the lock, which the thread takes first. */
void cell_thread_start(struct cell* c);

/* A flush made the cell's transactions durable up to generation: the
 * SYS_EVENT_COMMITTED event, on the CQ when it has room, and a cell in WAIT
 * becomes runnable (docs/m2.md 3). Nothing for a cell that has exited. */
void cell_committed(struct cell* c, uint64_t generation);

/* A frame the cell presented is on screen (docs/m4.md 2): the
 * SYS_EVENT_FRAME event, like cell_committed. */
void cell_frame(struct cell* c, uint64_t frame, uint64_t when_ns);
/* A space c maps as a snapshot through handle committed generation
 * (docs/kvr.md 2): one SYS_EVENT_REVISION per handle pending, with the
 * newest generation, like cell_committed. Under the lock. */
void cell_revision(struct cell* c, uint64_t handle, uint64_t generation);
/* An input record for its holder c (docs/m5.md 3): a move replaces the one
 * pending, the rest queue; delivered as SYS_EVENT_INPUT, c woken. Under the lock. */
void cell_input(struct cell* c, const struct sys_input* r);
/* How many records c lost to a full queue. */
uint64_t cell_input_dropped(const struct cell* c);
/* Messages were queued at an endpoint c holds (docs/m6.md 2, the port's):
 * onto its CQ while it has room, and c woken if it waits. Under the lock. */
void cell_deliver(struct cell* c);

#endif /* SV_CELL_H */
