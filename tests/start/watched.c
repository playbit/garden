/* A stalled gateway. Use real Cell results and the production reply
 * Channel without involving the agent socket or scheduling the reader. */
#define cell_main normal_init
#include "apps/init.c"
#undef cell_main

static int64_t             controls[WATCH_MAX];
static struct agent_target targets[WATCH_MAX];

static void spawn_waiter(unsigned i) {
    char    name[] = { 'w', 'a' + i / 10, '0' + i % 10, 0 };
    int64_t peer;
    controls[i] = boot_channel(&peer);
    struct started child;
    int64_t        slot = cell_start(
        SYS_CELL_ANY,
        ROLE_PLAIN,
        0,
        binaries[0].mem,
        binaries[0].size,
        NULL,
        name,
        peer,
        false,
        NO_OWNER,
        8 << 20,
        &child,
        NULL,
        NULL,
        NULL,
        SYS_SPACE_OPEN_DEFAULT_STORE);
    cell_assert(slot >= 0);
    struct cell* c = cell_add(slot, &child);
    cell_assert(c && finish(c, 0, &child, 0, name) == slot);
    targets[i] = (struct agent_target){ .cell = c->index, .incarnation = child.incarnation };
    watches[i] = (struct agent_completed){ .target = targets[i], .end.flags = WATCH_PENDING };
}

static const struct sys_event* next_message(int64_t reader) {
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)reader)
            return e;
        lifecycle(e);
        cell_event_done();
    }
}

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = boot->boot_cap;
    cell_msg_recv(boot_cap, 1);
    read_boot();
    self_look();
    int64_t reader;
    requests = cell_channel_create(SYS_CHANNEL_DEPTH, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &reader);
    cell_assert(requests > 0);
    for (unsigned i = 0; i < WATCH_MAX; i++)
        spawn_waiter(i);
    for (unsigned i = 0; i < WATCH_MAX; i++)
        cell_assert(!cell_msg_send(controls[i], NULL, 0, NULL, 0, SYS_MSG_NOW));
    while (live_count) {
        lifecycle(cell_event_wait());
        cell_event_done();
    }
    for (unsigned i = 0; i < WATCH_MAX; i++)
        drop(controls[i]);

    struct init_request q = { .flags = AGENT_START_WATCH };
    uint64_t            inc = 0;
    cell_assert(start_request(&q, &inc) == SYS_E_FULL);
    reply(INIT_STOP, 0, NULL, 0);

    /* Now let the gateway read. Its ordinary reply fits beside one notice. */
    cell_msg_recv(reader, 3);
    const struct sys_event* e = next_message(reader);
    cell_assert(e->size == 4 && e->payload[0] == INIT_COMPLETIONS);
    cell_event_done();
    e = next_message(reader);
    cell_assert(e->size == sizeof(struct init_reply) && e->payload[0] == INIT_STOP);
    cell_event_done();
    drain_completions();
    e = next_message(reader);
    cell_assert(e->size == sizeof watches);
    for (unsigned i = 0; i < WATCH_MAX; i++) {
        struct agent_completed w;
        memcpy(&w, e->payload + i * sizeof w, sizeof w);
        cell_assert(!memcmp(&w.target, &targets[i], sizeof w.target));
        cell_assert(w.end.code == 0 && w.end.flags == SYS_ENDED_READY);
    }
    cell_event_done();
    cell_assert(!notified && watch_for(0, 0) == watches);
    drop(requests);
    drop(reader);
    SAY("completion: stalled reader passed\n");
}
