#ifndef SV_MAILBOX_H
#define SV_MAILBOX_H

/* Private to the ring core and its mailbox. */
#include "sv/sv.h"

/* The share charged for an object of that owner; NULL for sv's own. */
static inline struct share* share_of(uint32_t owner) {
    return owner == OBJECT_OWNER_SV ? NULL : &sv_cell(owner)->share;
}

static inline uint64_t memory_map_size(const struct object* o) {
    return (o->size + SYS_MAP_ALIGN - 1) & ~(SYS_MAP_ALIGN - 1);
}

int64_t op_channel_create(struct cell* c, const struct sys_slot* s);
int64_t op_msg_send(struct cell* c, const struct sys_slot* s);
int64_t op_msg_recv(struct cell* c, const struct sys_slot* s);
int64_t op_cell_ready(struct cell* c, const struct sys_slot* s);
int64_t read_handles(
    struct cell*      c,
    uint64_t          d,
    uint64_t          e,
    const struct cap* ep,
    struct cap**      sent,
    struct msg_cap*   caps);
int64_t check_handles(
    struct cell*                 c,
    const struct sys_attachment* handles,
    uint64_t                     e,
    const struct cap*            ep,
    struct cap**                 sent,
    struct msg_cap*              caps);
void attachment_sent(struct cell* c, struct cap* k, const struct msg_cap* sent);
void mailbox_discard(void);
void mailbox_deliver(struct cell* c);
void cell_wake_if_waiting(struct cell* k);
void cell_receiver_full(struct cell* c);
void cell_notify_ended(struct cell* c, int64_t code);
void cell_caps_end(struct cell* c);

#endif /* SV_MAILBOX_H */
