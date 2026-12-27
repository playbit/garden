/* Isolated reach_unreached. One thread owns the object and message
 * tables. A successful walk returns candidates, never discards them. */
#include "bedrock/cap.c"
#include "bedrock/mem.h"
#include "bedrock/test/trial.h"

int bedrock_locked(void) {
    return 1;
}
_Noreturn void host_exit_group(int64_t code) {
    linux_exit_group(code);
}

enum { ROWS = 4096, RECORDS = 4096 };
#include "bedrock/test/reach.h"

typedef uint32_t attempt(uint32_t*);
extern uint32_t  probe_abi(uint32_t*, void*, void*, attempt*);

static struct graph {
    struct object   rows[ROWS];
    struct receiver roots[ROWS];
    struct message  records[RECORDS];
    uint64_t        used[RECORDS / 64];
} graph, before;

static struct result {
    uint8_t  marks[ROWS];
    uint32_t order[ROWS], out[ROWS];
    uint32_t found, lost;
} result, expected;

static void setup(uint32_t n) {
    if (n > ROWS || n % 2)
        finish("bad fixture size\n");
    memset(&graph, 0, sizeof graph);
    objects = graph.rows;
    object_top = n;
    object_made = ROWS;
    messages = graph.records;
    io_used = graph.used;
    io_top = io_first = 0;
    io_reserved = n * SYS_CHANNEL_DEPTH;
    message_seq = 0;
    for (uint32_t e = 0; e < n; e++) {
        objects[e].kind = SYS_OBJ_CHANNEL;
        objects[e].peer = e ^ 1;
        objects[e].queue.reserved = true;
    }
}

static void root(uint32_t e, bool dormant) {
    object_hold(e, SYS_RIGHT_RECV);
    if (dormant) {
        objects[e].dormant_receivers++;
    } else {
        graph.roots[e] = (struct receiver){ .object = e, .recv_held = 1 };
        objects[e].recv_first = &graph.roots[e];
        objects[e].recv_count = 1;
    }
}

static struct message* push(uint32_t e) {
    if (message_seq >= RECORDS)
        finish("fixture record limit\n");
    struct message* m = queue_push(object_queue(e), NULL, 0, NULL, 0, 0, 1, 65537);
    if (!m)
        finish("fixture queue full\n");
    m->payer = 0;
    return m;
}

static void attach(struct message* m, uint32_t e, uint32_t rights) {
    if (m->ncaps == SYS_MSG_CAPS)
        finish("fixture message full\n");
    object_hold(e, rights);
    m->caps[m->ncaps++] = (struct msg_cap){ .object = e, .rights = rights };
}

/* Poison every output, including the unused suffixes. Production
 * clears the mark prefix and writes only the two returned lists. */
static void prepare(void) {
    memset(&result, 0xa5, sizeof result);
    reached = result.marks;
    reach_list = result.order;
    reach_count = UINT32_MAX;
}

static void check(void) {
    result.found = reach_count;
    if (memcmp(&result, &expected, sizeof result) || memcmp(&graph, &before, sizeof graph))
        finish("wrong reachability or changed graph\n");
}

static void compare(uint32_t found, uint32_t lost) {
    memcpy(&before, &graph, sizeof graph);
    prepare();
    result.lost = probe_abi(result.out, NULL, NULL, reach_unreached);
    result.found = reach_count;
    if (result.found != found || result.lost != lost || memcmp(&graph, &before, sizeof graph))
        finish("bad C reachability\n");
    memcpy(&expected, &result, sizeof result);
    prepare();
    result.lost = probe_abi(result.out, NULL, NULL, shell_reach);
    check();
}

static void directed(void) {
    setup(0);
    compare(0, 0);

    /* A dormant loan at zero and a table RECV at 2. Queue 2 wraps
     * and repeats 4. A SEND on 6 cannot reach the 6/8 cycle. */
    setup(16);
    objects[10] = (struct object){ .kind = SYS_OBJ_MEMORY };
    objects[11] = (struct object){ 0 };
    root(0, true);
    root(2, false);
    attach(push(0), 5, SYS_RIGHT_RECV);
    object_queue(2)->head = SYS_CHANNEL_DEPTH - 1;
    struct message* m = push(2);
    attach(m, 4, SYS_RIGHT_RECV);
    attach(m, 6, SYS_RIGHT_SEND);
    attach(m, 10, SYS_RIGHT_READ);
    push(2);
    m = push(2);
    m->pending = 1;
    attach(m, 4, SYS_RIGHT_RECV);
    attach(m, 1, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    attach(push(4), 2, SYS_RIGHT_RECV);
    attach(push(8), 6, SYS_RIGHT_RECV);
    attach(push(6), 8, SYS_RIGHT_RECV);
    attach(push(12), 14, SYS_RIGHT_RECV);
    attach(push(14), 12, SYS_RIGHT_RECV);
    objects[12].discarded = objects[14].discarded = 1;
    compare(5, 2);
    static const uint32_t order[] = { 0, 2, 5, 4, 1 };
    if (memcmp(result.order, order, sizeof order) || result.out[0] != 6 || result.out[1] != 8)
        finish("wrong discovery or discard order\n");

    /* Every turn of the bound, including the last attachment in each
     * full message. Repeated edges must not grow the worklist. */
    setup(RECORDS / SYS_CHANNEL_DEPTH);
    root(0, false);
    for (uint32_t e = 0; e < object_top; e++) {
        for (uint32_t i = 0; i < SYS_CHANNEL_DEPTH; i++) {
            m = push(e);
            for (uint32_t k = 0; k < SYS_MSG_CAPS; k++)
                attach(m, (e + k + 1) % object_top, SYS_RIGHT_RECV);
        }
    }
    compare(object_top, 0);
}

/* Malformed private views never go to C, which treats a broken table
 * as fatal. Reject them without publishing a count or changing input. */
static void reject(void) {
    memcpy(&before, &graph, sizeof graph);
    prepare();
    if (shell_reach(result.out) != UINT32_MAX || reach_count != UINT32_MAX
        || memcmp(&graph, &before, sizeof graph))
        finish("accepted invalid graph\n");
}

static void invalid(void) {
    setup(4);
    root(2, false);
    struct queue*   q = object_queue(2);
    struct message* m = push(2);
    attach(m, 0, SYS_RIGHT_RECV);
    q->count = SYS_CHANNEL_DEPTH + 1;
    reject();
    q->count = 1;
    q->records[0] = io_top;
    reject();
    q->records[0] = 0;
    io_used[0] = 0;
    reject();
    io_used[0] = 1;
    m->ncaps = SYS_MSG_CAPS + 1;
    reject();
    m->ncaps = 1;
    m->caps[0].object = object_top;
    reject();
    struct reach x = { .top = ROWS };
    g_mailbox_reach(&x);
    if (x.action)
        finish("accepted exhausted walk\n");
}

static __attribute__((noinline)) uint64_t sample(attempt* run) {
    prepare();
    uint64_t start = ticks();
    uint32_t lost = run(result.out);
    uint64_t elapsed = ticks() - start;
    result.lost = lost;
    check();
    return elapsed;
}

static void timings(const char* label) {
    print_str(BEDROCK_STDERR, label);
    begin_samples(1);
    for (uint32_t i = 0; i < 10; i++) {
        uint64_t first = sample(i & 1 ? shell_reach : reach_unreached);
        uint64_t second = sample(i & 1 ? reach_unreached : shell_reach);
        print_pair(i, first, second);
    }
}

_Noreturn void bedrock_main(uint64_t* sp) {
    (void)sp;
    directed();
    invalid();
    /* Same cycle, first with no root, then with one table record. */
    setup(ROWS);
    for (uint32_t e = 0; e < ROWS; e++)
        attach(push(e), (e + 1) % ROWS, SYS_RIGHT_RECV);
    compare(0, ROWS);
    timings("cycle ");
    root(0, false);
    compare(ROWS, 0);
    timings("rooted ");
    finish("reach comparison passed\n");
}
