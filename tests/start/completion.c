/* A stalled gateway. Use real Cell results and the production reply
 * Channel without involving the agent socket or scheduling the reader. */
#define cell_main normal_init
#include "apps/init.c"
#undef cell_main

static struct started children[WATCH_MAX];
static int64_t        controls[WATCH_MAX + 1];
static int64_t        waiter_slots[WATCH_MAX];

static struct started spawn_waiter(unsigned i, int64_t* slot) {
    char    name[] = { i == WATCH_MAX ? 'f' : 'w', 'a' + i / 10, '0' + i % 10, 0 };
    int64_t peer;
    controls[i] = boot_channel(&peer);
    struct started child;
    *slot = cell_start(
        SYS_CELL_ANY,
        0,
        binaries[0].mem,
        binaries[0].size,
        NULL,
        name,
        peer,
        false,
        0,
        8 << 20,
        &child,
        NULL,
        NULL,
        NULL,
        SYS_SPACE_OPEN_DEFAULT_STORE);
    cell_assert(*slot >= 0);
    return child;
}

static const struct sys_event* next_message(void) {
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)boot_cap)
            cell_msg_recv(boot_cap, 1);
        else if (e->kind == SYS_EVENT_MESSAGE || e->kind == SYS_EVENT_ENDED)
            return e;
        cell_event_done();
    }
}

static void finish_waiter(void) {
    const struct sys_event* e = next_message();
    cell_assert(e->kind == SYS_EVENT_ENDED && e->size == sizeof(struct sys_ended));
    struct sys_ended end;
    memcpy(&end, e->payload, sizeof end);
    unsigned i = 0;
    while (i < WATCH_MAX && e->endpoint != (uint64_t)children[i].handle)
        i++;
    cell_assert(i < WATCH_MAX && end.code == 0 && end.flags == SYS_ENDED_READY);
    cell_event_done();
    int64_t h = children[i].handle;
    cell_assert(hcall(SYS_OP_CELL_TAKE, h, 0, 0, 0, 0, 0) == -SYS_EXIT_FAULTED);
    drop(h);
    children[i].handle = 0;
    drop(controls[i]);
    complete_launch((uint32_t)waiter_slots[i], children[i].incarnation, end);
}

static void unwired(void) {
    /* An OWNER refusal after spawn ends the unwired cell. No target was
     * published and the reservation is available to the next START. */
    int64_t        slot;
    struct started failed = spawn_waiter(WATCH_MAX, &slot);
    failed.owner_error = SYS_E_CLOSED;
    failed.watch = watch_for(0, 0);
    struct cell* c = cell_add(slot, &failed);
    cell_assert(c != NULL);
    uint8_t hash[SHA256_SIZE] = { 0 };
    cell_assert(finish_start(c, 0, &failed, 0, "unwired", hash, 0, 0) == SYS_E_CLOSED);
    cell_assert(!c->handle && watch_for(0, 0) == failed.watch);
    complete_launch(
        (uint32_t)slot, failed.incarnation, (struct sys_ended){ .code = SYS_EXIT_STOPPED });
    cell_assert(!notified);
    drop(controls[WATCH_MAX]);
}

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = boot->boot_cap;
    cell_msg_recv(boot_cap, 1);
    read_boot();
    self_look();
    int64_t reader;
    requests = cell_channel_create(SYS_CHANNEL_DEPTH, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &reader);
    cell_assert(requests > 0);
    unwired();
    for (unsigned i = 0; i < WATCH_MAX; i++) {
        children[i] = spawn_waiter(i, &waiter_slots[i]);
        watches[i] = (struct agent_completed){
            .target = { .cell = (uint32_t)waiter_slots[i], .incarnation = children[i].incarnation },
            .end.flags = WATCH_PENDING
        };
    }
    for (unsigned i = 0; i < WATCH_MAX; i++)
        cell_assert(!cell_msg_send(controls[i], NULL, 0, NULL, 0, SYS_MSG_NOW));
    for (unsigned i = 0; i < WATCH_MAX; i++)
        finish_waiter();

    struct init_request q = { .flags = AGENT_START_WATCH };
    int                 later = 0;
    uint64_t            inc = 0;
    cell_assert(start_request(&q, &later, &inc) == SYS_E_FULL);
    reply(INIT_STOP, 0, NULL, 0);

    /* Now let the gateway read. Its ordinary reply fits beside one notice. */
    cell_msg_recv(reader, 3);
    const struct sys_event* e = next_message();
    cell_assert(
        e->endpoint == (uint64_t)reader && e->size == 4 && e->payload[0] == INIT_COMPLETIONS);
    cell_event_done();
    e = next_message();
    cell_assert(
        e->endpoint == (uint64_t)reader && e->size == sizeof(struct init_reply)
        && e->payload[0] == INIT_STOP);
    cell_event_done();
    completions();
    e = next_message();
    cell_assert(e->endpoint == (uint64_t)reader && e->size == sizeof watches);
    for (unsigned i = 0; i < WATCH_MAX; i++) {
        struct agent_completed w;
        memcpy(&w, e->payload + i * sizeof w, sizeof w);
        cell_assert(
            w.target.cell == waiter_slots[i] && w.target.incarnation == children[i].incarnation);
        cell_assert(w.end.code == 0 && w.end.flags == SYS_ENDED_READY);
    }
    cell_event_done();
    cell_assert(!notified && watch_for(0, 0) == watches);
    drop(requests);
    drop(reader);
    SAY("completion: stalled reader passed\n");
}
