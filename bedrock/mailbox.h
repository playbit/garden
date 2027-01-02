#ifndef BEDROCK_MAILBOX_H
#define BEDROCK_MAILBOX_H

/* Private to the ring core and its mailbox. */
#include "bedrock/bedrock.h"

/* The share charged for an object of that owner; NULL for Bedrock's own. */
static inline struct share* share_of(uint32_t owner) {
    return owner == OBJECT_OWNER_BEDROCK ? NULL : &bedrock_cell(owner)->share;
}

static inline uint64_t memory_map_size(const struct object* o) {
    return (o->size + SYS_MAP_ALIGN - 1) & ~(SYS_MAP_ALIGN - 1);
}

void    mailbox_release_memory(uint32_t object);
int64_t mailbox_page_request(struct cell* c, const struct sys_slot* s);
void    mailbox_page_finish(struct cell* c);
int64_t op_channel_create(struct cell* c, const struct sys_slot* s);
int64_t mailbox_pending(struct cell* c, uint32_t peer, struct message* m, bool offer);
int64_t op_msg_send(struct cell* c, const struct sys_slot* s);
int64_t op_msg_withdraw(struct cell* c, const struct sys_slot* s);
int64_t op_msg_recv(struct cell* c, const struct sys_slot* s);
int64_t op_cell_ready(struct cell* c, const struct sys_slot* s);
int64_t op_cell_take(struct cell* c, const struct sys_slot* s);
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
/* What sending the n attachments read_handles read costs the sender's
 * share, in objects: a message's Space capabilities are paid for by it
 * while they travel (bedrock/cap.h, struct message, payer), one for each
 * that is lent or that its table held with no charge; one whose charge
 * the table paid passes it on (attachment_sent). read_handles refused
 * a send whose share has no room for the cost. */
uint32_t attachments_cost(struct cap* const* sent, const struct msg_cap* caps, uint64_t n);
void     attachment_sent(struct cell* c, struct cap* k, const struct msg_cap* sent);
void     mailbox_discard(void);
void     mailbox_deliver(struct cell* c);
void     cell_wake_if_waiting(struct cell* k);
void     cell_receiver_full(struct cell* c);
void     cell_notify_ended(struct cell* c, int64_t code);
void     cell_group_release(struct cell* c);
void     cell_caps_end(struct cell* c);

#endif /* BEDROCK_MAILBOX_H */
