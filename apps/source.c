/* apps/source: the source cell (docs/source.md 1 and 6). It holds the
 * source graph in its default store, lang/graph.c with the compiler beside
 * it, serves the operations the gateway forwards from the agent port
 * (cell/source.h), and meets the refs of another Garden when the
 * replicator fills its store (docs/source.md 5). Its boot capability is
 * its end of the Channel to the gateway; init starts it under the label
 * source in every kind of run (apps/init.c, start_source), so that its
 * default store, the graph, is one store from boot to boot and the same
 * tree in every Garden.
 *
 * An operation's output and its diagnostics go through lang's sinks
 * (lang/out.h) into records in the reply object, which go to the gateway
 * in PARTs and a DONE; the cell's own lines, and what a meet says with no
 * one asking, go to its log. After an operation that changed the store,
 * the store is compacted by the Mac's rule (docs/source.md 4: when the
 * operation made it take a block and it holds four or more) and its space
 * committed alone with SYNC, before the DONE: a DONE is the word that the
 * write is kept. lang's C library here is lang/cell/libc.c's.
 *   ./run.sh agent=1 incognito=1 gateway=0 source=1 _build/apps/gateway.g.bin
 *       _build/apps/source.bin, then _build/garden src import src */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "cell/cell.h"
#include "cell/source.h"
#include "cell/build.h"
#include "cell/build_cache.h"
#include "cell/system_assets.h"
#include "lib/sha256.h"
#include "lang/edit_review.h"
#include "lang/graph_in.h"
#include "lang/share.h"
#include "lang/out.h"

_Static_assert(
    SOURCE_COLUMNS_MIN == FMT_COLUMNS_MIN && SOURCE_COLUMNS_MAX == FMT_COLUMNS_MAX,
    "SHOW's width is the one lang lays a definition out at");

#define SAY(s) cell_write(s, sizeof s - 1)

/* The compaction rule's floor, as lang/cmdgraph.c's: a compaction for
 * every 2 MiB written past four blocks. */
#define COMPACT_AT 4u

static struct graph graph;
static int64_t      gateway;  /* the Channel to the gateway, the boot capability */
static int64_t      store;    /* the default store's space, for its commits */
static const char*  transfer; /* the gateway's transfer object, READ, from its first text */
static uint8_t*     answers;  /* the reply object, WRITE, or a review's stack */
static uint32_t     answers_size = SOURCE_REPLY_SIZE;
static int64_t      answers_mem;
static int          answers_sent; /* its READ clone went with an answer */
static uint32_t     answered;     /* bytes of records in it */
static uint32_t     open_at;      /* the record being extended: its header's offset */
static uint32_t     open_type;    /* its type, 0 for none */
static int          serving;      /* a request is being served: the sinks are its answer's */
static int          notice;       /* the replicator filled the store since the last meet */

static int64_t  peer_port;
static int      ap_link, ap_pending, status_watched;
static uint64_t closed_ap_port, ap_attempt;
static uint8_t  publish_root[32];
static enum { PUB_NONE, PUB_WAITING, PUB_SERVING, PUB_FAILED } publication;
static struct share_peer      peer;
static struct share_stream    stream;
static struct share_inventory closure;
static uint64_t               started, elapsed;
static int                    credit, fetch_failed;
/* Add returns before the inventory arrives. Keep a bounded diagnostic for
 * status so the caller can distinguish a capacity refusal from a lost link. */
static char     fetch_error[256];
static uint32_t fetch_error_size;
static int      receiving;
/* A multipart gateway reply may begin with one pull outstanding. Keep those bytes in
 * order until the graph readers close. */
static uint8_t deferred[SYS_MSG_MAX];
static int32_t deferred_size = -1;

static void fail(const char* what) {
    SAY("source: FAILED: ");
    cell_write(what, strlen(what));
    SAY("\n");
    cell_exit(1);
}

/* The graph is the only user of the page pool in this cell. Keep one
 * contiguous run, extending it in place as larger trees reach the end.
 * No data stacks or other runs can intervene. Stay below the boot block,
 * which cell_pool_run would skip. */
static uintptr_t work_end;

static void grow_work(uintptr_t end) {
    if (end <= work_end)
        return;
    uint32_t pages = (uint32_t)((end - work_end + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE);
    if ((uintptr_t)cell_pool_run(pages) != work_end)
        fail("cannot grow graph workspace");
    work_end += (uintptr_t)pages * SYS_PAGE_SIZE;
}

/* ---- the answer --------------------------------------------------------- */

static void wait_taken(void);

/* The records so far to the gateway: a PART, or the DONE with the status;
 * the reply object's READ clone with the first. */
static void answer_send(uint32_t kind, int64_t status) {
    struct source_reply a = { .kind = kind, .bytes = answered, .status = status };
    int64_t             clone = 0;
    if (!answers_sent) {
        clone = cell_cap_clone(answers_mem, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
        if (clone < 0) {
            fail("CAP_CLONE of the reply object");
        }
        answers_sent = 1;
    }
    if (cell_msg_send(gateway, &a, sizeof a, clone != 0 ? &clone : NULL, clone != 0 ? 1 : 0, 0) < 0)
    {
        fail("an answer to the gateway");
    }
    answered = 0;
    open_type = 0;
}

/* Room for a record's header and at least need bytes of its payload,
 * made by a PART when there is not; need is at most what an empty object
 * holds after a header. */
static void answer_room(uint32_t need) {
    if (answers_size - answered < sizeof(struct agent_header) + need) {
        answer_send(SOURCE_PART, 0);
        wait_taken();
    }
}

/* A new record of type at the end of the object, with room for need
 * bytes of its payload: its header's offset. */
static uint32_t record_open(uint32_t type, uint32_t need) {
    answer_room(need);
    struct agent_header h = { .type = type, .size = 0 };
    uint32_t            at = answered;
    memcpy(answers + at, &h, sizeof h);
    answered += sizeof h;
    open_at = at;
    open_type = type;
    return at;
}

static void record_grow(const void* bytes, uint32_t n) {
    struct agent_header h;
    memcpy(&h, answers + open_at, sizeof h);
    memcpy(answers + answered, bytes, n);
    answered += n;
    h.size += n;
    memcpy(answers + open_at, &h, sizeof h);
}

/* An answer's OUT or ERR bytes, a stream's run of them one record as far
 * as the object holds it. */
static void answer_bytes(uint32_t type, const char* bytes, uint32_t len) {
    while (len != 0) { /* Bound: every turn takes at least a byte */
        if (open_type != type || answered == answers_size) {
            record_open(type, 1);
        }
        uint32_t room = answers_size - answered;
        uint32_t n = len < room ? len : room;
        record_grow(bytes, n);
        bytes += n;
        len -= n;
    }
}

/* ---- the log ------------------------------------------------------------ */

/* What lang says with no one asking, a meet's lines, to the log after
 * "source: ", a line at a time. */
static char     line[4096];
static uint32_t line_len;

static void log_bytes(const char* bytes, uint32_t len) {
    for (uint32_t i = 0; i < len; i++) {
        if (line_len == sizeof line - 1 || bytes[i] == '\n') {
            SAY("source: ");
            cell_write(line, line_len);
            SAY("\n");
            line_len = 0;
            if (bytes[i] == '\n') {
                continue;
            }
        }
        line[line_len++] = bytes[i];
    }
}

/* lang/cell/libc.c's abort and exit call this before the cell ends, on an
 * internal fault of lang's: the answer's OUT and ERR records not yet sent,
 * what lang said last among them, to the log, where they are then said and
 * not lost with the reply object. */
void lang_cell_last_words(void);
void lang_cell_last_words(void) {
    uint32_t at = 0;
    /* Bound: every turn moves at past a record of the object */
    while (serving && answered - at >= sizeof(struct agent_header)) {
        struct agent_header h;
        memcpy(&h, answers + at, sizeof h);
        if (h.size > answered - at - (uint32_t)sizeof h) {
            break;
        }
        if (h.type == AGENT_SOURCE_OUT || h.type == AGENT_SOURCE_ERR) {
            log_bytes((const char*)answers + at + sizeof h, h.size);
        }
        at += (uint32_t)sizeof h + h.size;
    }
    if (line_len != 0) {
        log_bytes("\n", 1);
    }
}

/* lang's two sinks: a request's answer while one is served, else the log. */
static int                      private_build;
static struct build_error_reply build_failure;
static uint32_t                 diagnostic_size;
static void                     sink_write(void* arg, const char* bytes, uint32_t len) {
    uint32_t type = (uint32_t)(uintptr_t)arg;
    if (receiving && type == AGENT_SOURCE_ERR) {
        uint32_t n = sizeof fetch_error - fetch_error_size;
        if (n > len)
            n = len;
        memcpy(fetch_error + fetch_error_size, bytes, n);
        fetch_error_size += n;
    }
    if (private_build && type == AGENT_SOURCE_ERR) {
        uint32_t n = sizeof build_failure.diagnostic - diagnostic_size;
        if (n > len)
            n = len;
        memcpy(build_failure.diagnostic + diagnostic_size, bytes, n);
        diagnostic_size += n;
    }
    if (serving) {
        answer_bytes(type, bytes, len);
    } else {
        log_bytes(bytes, len);
    }
}

static struct out sink_out = { sink_write, (void*)(uintptr_t)AGENT_SOURCE_OUT };
static struct out sink_err = { sink_write, (void*)(uintptr_t)AGENT_SOURCE_ERR };

/* Only verified emitter output enters the backend. The graph reader remains
 * open across the job. The gateway owns the request slot until DONE. */
static int64_t             compiler, build_jobs;
static uint8_t             sdk_digest[32], frontend[32], backend[32]; /* Source and compiler */
static uint8_t*            job_bytes;
static const uint8_t*      job_binary; /* a build's binary, until its request is answered */
static int64_t             job_memory; /* the compiler's Memory, which holds job_binary */
static struct build_result job;

static uint64_t retired_compiler;
static uint32_t build_id;
/* The serialized build reuses the resolved tree's model for its input. */
_Static_assert(EDIT_BYTES_MAX <= BUILD_C_MAX, "the build buffer holds canonical source");
static uint8_t*            build_buffer;
static uint32_t            unit_size, received;
static struct build_header build_reply;
static const char*         port_failure;
static int                 info_ready, awaiting_binary, complete;

static void emit_bytes(void* arg, const char* bytes, uint32_t n) {
    (void)arg;
    if (unit_size > BUILD_C_MAX || n > BUILD_C_MAX - unit_size) {
        unit_size = BUILD_C_MAX + 1;
        return;
    }
    memcpy(build_buffer + unit_size, bytes, n);
    unit_size += n;
}

static void retire_compiler(void) {
    if (!compiler)
        return;
    retired_compiler = (uint64_t)compiler;
    if (cell_cap_drop(compiler) < 0)
        fail("drop build port");
    compiler = 0;
}

static int reply_header(void) {
    if (build_reply.magic != BUILD_MAGIC)
        return 0;
    if (!info_ready)
        return build_reply.kind == BUILD_INFO && !build_reply.id && build_reply.size == 32;
    if (!awaiting_binary || build_reply.id != build_id)
        return 0;
    if (build_reply.kind == BUILD_BINARY)
        return build_reply.size > 32 && build_reply.size <= 32 + BUILD_BINARY_MAX;
    return build_reply.kind == BUILD_ERROR && build_reply.size >= sizeof(struct build_error)
        && build_reply.size <= sizeof(struct build_error) + BUILD_DIAG_MAX;
}

static int peer_event(const struct sys_event* e);

static int compiler_event(const struct sys_event* e) {
    if (e->kind == SYS_EVENT_ROOM) {
        /* NOW | ROOM senders share the cell-wide retry at the pending
         * limit. The raw peer may need it during a compiler wait too. */
        if (!e->endpoint) {
            peer_event(e);
            return 1;
        }
        return e->endpoint == (uint64_t)compiler || e->endpoint == retired_compiler;
    }
    if (e->kind != SYS_EVENT_MESSAGE)
        return 0;
    if (build_jobs && e->endpoint == (uint64_t)build_jobs) {
        if ((e->size != sizeof(struct build_request) && e->size != 32
             && e->size != sizeof(struct build_choice))
            || e->ncaps != 1)
            fail("invalid competing build request");
        cell_msg_recv(build_jobs, 1);
        int64_t reply = (int64_t)e->caps[0], busy = SYS_E_BUSY;
        int64_t sent = cell_msg_send(reply, &busy, sizeof busy, NULL, 0, SYS_MSG_NOW);
        if ((sent < 0 && sent != SYS_E_CLOSED) || cell_cap_drop(reply) < 0)
            fail("busy build reply");
        return 1;
    }
    if (retired_compiler && e->endpoint == retired_compiler)
        return 1;
    if (!compiler || e->endpoint != (uint64_t)compiler)
        return 0;
    const uint8_t* p = e->payload;
    uint32_t       left = e->size;
    if (!left || e->ncaps) {
        port_failure = "build port closed";
        retire_compiler();
    }
    while (compiler && left) {
        if (complete || (info_ready && !awaiting_binary)) {
            port_failure = "unsolicited compiler reply";
            retire_compiler();
            break;
        }
        int      header = received < sizeof build_reply;
        uint32_t offset = header ? received : received - sizeof build_reply;
        uint8_t* dst = header ? (uint8_t*)&build_reply : info_ready ? build_buffer : sdk_digest;
        uint32_t n = (header ? sizeof build_reply : build_reply.size) - offset;
        if (n > left)
            n = left;
        memcpy(dst + offset, p, n);
        p += n;
        left -= n;
        received += n;
        if (received >= sizeof build_reply && !reply_header()) {
            port_failure = "invalid compiler reply header";
            retire_compiler();
        } else if (
            received == sizeof build_reply + build_reply.size && received >= sizeof build_reply)
        {
            if (info_ready)
                complete = 1;
            else
                info_ready = 1;
            received = 0;
        }
    }
    if (compiler)
        cell_msg_recv(compiler, 1);
    return 1;
}

static uint64_t build_now(void) {
    return (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
}

enum compiler_wait { WAIT_INFO, WAIT_ROOM, WAIT_REPLY };

/* Leave unrelated events for the ordinary loop. Wait for arrivals after
 * the scan, even if those events are still unread. */
static const char* wait_compiler(enum compiler_wait want, uint64_t until) {
    while (compiler && build_now() < until) {
        uint32_t head = cell_event_head();
        bool     handled = false;
        for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
            const struct sys_event* e = cell_event_peek(i);
            if (!e)
                break;
            if (compiler_event(e)) {
                bool room = e->kind == SYS_EVENT_ROOM;
                cell_event_remove(i);
                if (want == WAIT_ROOM && room)
                    return NULL;
                handled = true;
                break;
            }
        }
        if (compiler && ((want == WAIT_INFO && info_ready) || (want == WAIT_REPLY && complete)))
            return NULL;
        if (!handled && cell_wait_after(head, until) == SYS_E_FULL)
            return "build completion queue is full";
    }
    if (!compiler)
        return port_failure ? port_failure : "build port unavailable";
    if (want == WAIT_ROOM)
        return "compiler upload deadline expired";
    return want == WAIT_INFO ? "compiler INFO deadline expired" : "compiler reply deadline expired";
}

#ifdef LLVM_CONTROL
static char* emit_passes; /* the graph's have no room for the emitter */

/* A ROOM is a hint. Retain this slice until the port accepts it. */
static const char* send_unit(const void* data, uint32_t size, uint64_t until) {
    const uint8_t* p = data;
    while (size) {
        if (build_now() >= until)
            return "compiler upload deadline expired";
        uint32_t n = size > SYS_MSG_MAX ? SYS_MSG_MAX : size;
        int64_t  r = cell_msg_send(compiler, p, n, NULL, 0, SYS_MSG_NOW | SYS_MSG_ROOM);
        if (r == SYS_E_AGAIN) {
            const char* failure = wait_compiler(WAIT_ROOM, until);
            if (failure)
                return failure;
            continue;
        }
        if (r != 0)
            return "build port send failed";
        p += n;
        size -= n;
    }
    return NULL;
}
#endif

/* Stop new deliveries and release any reply already in the CQ. */
static void cancel_reply(int64_t reply) {
    (void)hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)reply, 0, 0, 0, 0, 0);
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES;) {
        const struct sys_event* e = cell_event_peek(i);
        if (!e)
            break;
        if (e->endpoint == (uint64_t)reply) {
            for (uint32_t c = 0; c < e->ncaps; c++)
                cell_cap_drop((int64_t)e->caps[c]);
            cell_event_remove(i);
        } else
            i++;
    }
}

/* A private build's result to init on reply, and then its binary through
 * the object the two share, a piece for each offset init asks for
 * (cell/build_cache.h), until the last piece, init's end of the Channel
 * or the deadline. What the result's send gave. A credit stands while a
 * request is awaited, so that init's drop of its end is heard, and
 * nothing of reply is left on the queue for the loop that follows. */
static int64_t job_answer(int64_t reply, uint64_t deadline) {
    cell_msg_recv(reply, 1);
    int64_t  sent = cell_msg_send(reply, &job, sizeof job, NULL, 0, 0);
    uint64_t at = 0;
    int      open = sent == 0;
    while (open && at < job.meta.size && build_now() < deadline) {
        uint32_t head = cell_event_head();
        bool     handled = false;
        for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
            const struct sys_event* e = cell_event_peek(i);
            if (!e)
                break;
            if (e->endpoint != (uint64_t)reply)
                continue;
            handled = true;
            uint64_t asked = UINT64_MAX; /* a CLOSED, or what is no request: the end */
            if (e->kind == SYS_EVENT_MESSAGE && e->size == sizeof asked && !e->ncaps)
                memcpy(&asked, e->payload, sizeof asked);
            open = asked == at;
            if (!open)
                sent = (int64_t)asked < 0 && e->kind == SYS_EVENT_MESSAGE
                         ? (int64_t)asked
                         : SYS_E_CLOSED;
            cell_event_remove(i);
            if (!open)
                break;
            uint64_t n = job.meta.size - at;
            if (n > INIT_TRANSFER_SIZE)
                n = INIT_TRANSFER_SIZE;
            memcpy(job_bytes, job_binary + at, n);
            at += n;
            if (at < job.meta.size)
                cell_msg_recv(reply, 1);
            sent = cell_msg_send(reply, &asked, sizeof asked, NULL, 0, 0);
            open = sent == 0;
            break;
        }
        if (!handled && cell_wait_after(head, deadline) == SYS_E_FULL) {
            sent = SYS_E_FULL;
            break;
        }
    }
    cancel_reply(reply);
    return at == job.meta.size || sent < 0 ? sent : SYS_E_CLOSED;
}

/* The request is over: its result goes, and the mapping with it. */
static void job_release(void) {
    if (job_memory && cell_cap_drop(job_memory) < 0)
        fail("drop build result");
    job_memory = 0;
    job_binary = NULL;
}

#ifdef LLVM_CONTROL
/* The service's framed reply: a binary with its digest, or a diagnostic. */
static int service_result(void) {
    if (build_reply.kind == BUILD_BINARY) {
        uint8_t digest[32];
        job_binary = build_buffer + sizeof digest;
        job.meta.size = build_reply.size - sizeof digest;
        sha256(job_binary, job.meta.size, digest);
        if (!memcmp(digest, build_buffer, sizeof digest))
            return 0;
        out_put(&sink_err, "source: compiler returned a binary with the wrong digest\n");
    } else {
        struct build_error error;
        memcpy(&error, build_buffer, sizeof error);
        int valid =
            error.stage == BUILD_SERVICE
                ? error.status >= BUILD_SETUP && error.status <= BUILD_OUTPUT
                : error.stage <= BUILD_FLATTEN && (error.status & 255)
                      && !(error.status & 0x7fffff00u);
        if (valid && error.truncated <= 1) {
            out_printf(
                &sink_err,
                "source: backend stage %u status %u%s: ",
                error.stage,
                error.status,
                error.truncated ? " (diagnostic truncated)" : "");
            out_bytes(
                &sink_err, (char*)build_buffer + sizeof error, build_reply.size - sizeof error);
            out_put(&sink_err, "\n");
            if (error.stage == BUILD_SERVICE && error.status == BUILD_TIMEOUT)
                retire_compiler();
            return 2;
        }
        out_put(&sink_err, "source: invalid compiler diagnostic\n");
    }
    retire_compiler();
    return 2;
}
#endif

/* Check job_binary, of job.meta.size bytes, against the request, and name
 * it by its digest. Init checks the bytes it receives on its own. */
static int build_result(const struct build_export* x) {
    uint32_t n = job.meta.size;
    sha256(job_binary, n, job.meta.binary);
    if (x && x->kind == EXPORT_RUNTIME) {
        if (n >= SYS_RUNTIME_HEADER + 4 && n <= SYS_RUNTIME_MAX
            && !memcmp(job_binary, SYS_RUNTIME_TAG, sizeof SYS_RUNTIME_TAG))
            return 0;
        out_put(&sink_err, "source: invalid runtime build\n");
        return 2;
    }
    if (x && x->kind == EXPORT_LINK
        && (n < SYS_BINARY_SHARED || memcmp(job_binary + SYS_BINARY_RUNTIME, x->runtime, 32)))
    {
        out_put(&sink_err, "source: wrong runtime in linked app\n");
        return 2;
    }
    struct sys_program trailer = { 0 };
    if (n >= sizeof trailer)
        memcpy(&trailer, job_binary + n - sizeof trailer, sizeof trailer);
    if (memcmp(trailer.magic, SYS_PROGRAM_MAGIC, 8)
        || memcmp(trailer.key.code, job.identity.program, 32))
    {
        out_put(&sink_err, "source: compiler returned the wrong program trailer\n");
        return 2;
    }
    struct cell_asset_manifest m;
    if (!cell_assets(job_binary, n, &m)) {
        out_put(&sink_err, "source: malformed executable blob manifest\n");
        return 2;
    }
    static uint8_t slots[BLOBS_MAX][32];
    uint32_t       count = blob_slots(graph.ck, slots);
    if (count != m.count || (count && memcmp(m.slots, slots, count * sizeof slots[0]))) {
        out_put(&sink_err, "source: executable blob manifest differs from the checked program\n");
        return 2;
    }
    return 0;
}

/* Emitted fault locations name lines in the person's canonical files.
 * Stored full forms have different line breaks. Render the same short
 * forms as graph_export while the checked bindings and snapshot are live.
 * The C buffer is free until the front end has parsed those files. */
static int build_files(struct graph* g) {
    struct unit* u = &g->u;
    uint32_t     lengths[FILES_MAX];
    uint32_t     size = 0;
    for (uint32_t i = 0; i < u->file_count; i++) {
        fmt_file(u, i, FMT_SHORT);
        if (u->out_overflow || u->out_len > EDIT_BYTES_MAX - size) {
            out_put(g->err, "source: canonical build files exceed the compiler's source limit\n");
            return 2;
        }
        memcpy(build_buffer + size, u->out, u->out_len);
        lengths[i] = u->out_len;
        size += lengths[i];
    }
    memcpy(u->src, build_buffer, size);
    u->src_len = 0;
    u->quote_bytes = 0;
    u->tok_count = 0;
    for (uint32_t i = 0; i < u->file_count; i++) {
        if (!tree_lex(u, &u->files[i], lengths[i]))
            return 2;
    }
    return parse(u) || check_begin(g->ck, u);
}

/* Reserve the host's complete job and terminal-reply budget before sending
 * any frame. Expiring a source search leaves the compiler available on retry. */
static uint64_t lookup_deadline;
static int      lookup_expired(void) {
    return build_now() >= lookup_deadline;
}

/* The definition that each program found by its code hash was read from.
 * Both name contents, so an entry stays true whatever becomes of the tree
 * it was found in. The definition can be collected, and is checked again
 * before it is built. The oldest entry goes first. */
#define KNOWN_MAX 1024 /* src/ has 370 mains */
static struct {
    uint8_t program[32], source[32];
} known[KNOWN_MAX];
static uint32_t known_count; /* the entries ever added */

static uint32_t find_known(const uint8_t program[32]) {
    uint32_t count = known_count < KNOWN_MAX ? known_count : KNOWN_MAX;
    uint32_t i = 0;
    while (i < count && memcmp(known[i].program, program, 32))
        i++;
    return i < count ? i : UINT32_MAX;
}

static void keep_known(struct graph* g, uint32_t d) {
    static const uint8_t zero[32];
    struct checker*      ck = g->ck;
    if (ck->defs[d].kind != D_FN || ck->defs[d].binary || !memcmp(ck->program_hash[d], zero, 32))
        return;
    char           name[DEF_STR_MAX];
    const uint8_t* source = graph_model_source(g, def_str(ck, d, name));
    if (!source)
        return;
    uint32_t i = find_known(ck->program_hash[d]);
    if (i == UINT32_MAX)
        i = known_count++ % KNOWN_MAX;
    memcpy(known[i].program, ck->program_hash[d], 32);
    memcpy(known[i].source, source, 32);
}

/* A program can have the code hash and still fail its checks. The lookup
 * ends there, with what they said: it fails them in every tree. */
enum lookup { LOOKUP_FOUND = 0, LOOKUP_REFUSED = 2, LOOKUP_ABSENT = 3 };

/* Load the requested program with only what it reaches. A definition that
 * cannot be read, such as one of an old text-only tree, fails without a word.
 * Another tree can have the program in a form that can. */
static enum lookup read_known(struct graph* g, char name[DEF_STR_MAX]) {
    uint32_t i = find_known(job.identity.program);
    if (i == UINT32_MAX)
        return LOOKUP_ABSENT;
    uint32_t said = diagnostic_size;
    if (share_walk(g, known[i].source, &closure, name) != SHARE_OK)
        return diagnostic_size > said ? LOOKUP_REFUSED : LOOKUP_ABSENT;
    if (memcmp(g->ck->program_hash[g->ck->root], job.identity.program, 32))
        return LOOKUP_ABSENT;
    return graph_read_checked(g) ? LOOKUP_REFUSED : LOOKUP_FOUND;
}

/* Search the loaded source. Once found, keep every main it hashed too: Home
 * starts several from one tree, and a search of main takes most of a second. */
static enum lookup search(struct graph* g, char name[DEF_STR_MAX]) {
    if (!run_find_program(g->ck, g->passes, job.identity.program, name, lookup_expired))
        return LOOKUP_ABSENT;
    /* What the roots before it said is not about this program, and can
     * have filled the buffer that its own diagnostic needs. */
    diagnostic_size = 0;
    for (uint32_t d = 1; d < g->ck->def_count; d++)
        if (tok_is(g->ck, g->ck->defs[d].tok, "main"))
            keep_known(g, d);
    keep_known(g, names_full(g->ck, name)); /* it can have been the oldest */
    return read_known(g, name);
}

/* Keep both graph readers through the host reply. */
static enum lookup find_tree(struct graph* g, const uint8_t root[32], char name[DEF_STR_MAX]) {
    return graph_tree_read(g, root, 0) ? LOOKUP_ABSENT : search(g, name);
}
static enum lookup find_root(struct graph* g, const uint8_t root[32], char name[DEF_STR_MAX]) {
    return share_walk(g, root, &closure, name) != SHARE_OK || graph_read_loaded(g, 0)
             ? LOOKUP_ABSENT
             : search(g, name);
}
static uint8_t job_source[32];
/* A named prog may be several edges below the root. The union check
 * already hashed those targets. The final named flags cover just one
 * image. Never try arbitrary functions, pins or refs for this request. */
static int find_member(struct graph* g, char name[DEF_STR_MAX], bool kept) {
    struct checker* ck = g->ck;
    if (!kept && share_walk(g, job_source, &closure, name) != SHARE_OK)
        return 2;
    for (uint32_t d = 1; d < ck->def_count; d++) {
        if (ck->defs[d].kind == D_FN && !memcmp(ck->program_hash[d], job.identity.program, 32)) {
            def_str(ck, d, name);
            return names_full(ck, name) == d ? graph_read_checked(g) : 2;
        }
    }
    out_put(g->err, "source: program outside the selected closure\n");
    return 2;
}

/* The selection that a START linked last (apps/source_directory.h). */
static uint8_t previewed[32];

static int find_build(struct graph* g, char name[DEF_STR_MAX], bool kept) {
    static const uint8_t zero[32];
    if (!memcmp(job.identity.program, zero, 32))
        return 2;
    if (memcmp(job_source, zero, 32))
        return find_member(g, name, kept);
    enum lookup found = read_known(g, name);
    if (found != LOOKUP_ABSENT)
        return found;
    /* Init asks for a preview's child programs before it starts it. They are
     * most likely nowhere else, and one unfinished session can use up the
     * time. The definitions are only a cache, which COLLECT can have emptied. */
    if (memcmp(previewed, zero, 32) && (found = find_root(g, previewed, name)) != LOOKUP_ABSENT)
        return found;
    uint8_t       head[32], main_root[32] = { 0 };
    struct commit commit;
    /* Installed packages, including their checked children, are available
     * independently of how much editing history this Garden has retained. */
    struct share_roots roots;
    if (!share_roots(g, &roots))
        return 2;
    for (uint32_t i = 0; i < roots.count; i++) {
        if (lookup_expired())
            return 2;
        if ((roots.flags[i] & (SHARE_INSTALLED | SHARE_ON_DEMAND))
            && (found = find_root(g, roots.id[i], name)) != LOOKUP_ABSENT)
            return found;
    }
    if (lookup_expired())
        return 2;
    if (graph_ref_get(g, g->r0, "main", head) > 0 && graph_commit_get(g, g->r0, head, &commit)) {
        memcpy(main_root, commit.root, 32);
        if ((found = find_tree(g, main_root, name)) != LOOKUP_ABSENT)
            return found;
    }
    struct kv_cursor local;
    uint8_t          prefix = KEY_SESSION;
    for (int64_t r = kv_seek(g->s, g->r1, &local, &prefix, 1); !r && local.key[0] == prefix;
         r = kv_next(g->s, &local))
    {
        if (lookup_expired())
            return 2;
        if (local.key_len < 2 || local.key_len > 1 + GRAPH_NAME_MAX)
            continue;
        char label[GRAPH_NAME_MAX + 1] = { 0 };
        memcpy(label, local.key + 1, local.key_len - 1);
        struct session session;
        if (graph_session_get(g, label, &session) > 0 && memcmp(session.root, main_root, 32)
            && (found = find_tree(g, session.root, name)) != LOOKUP_ABSENT)
            return found;
    }
    struct kvt_cursor c;
    prefix = KEY_OBJECT;
    for (int64_t r = kvt_seek(&g->t, g->r0, &c, &prefix, 1); !r && c.key[0] == prefix;
         r = kvt_next(&g->t, &c))
    {
        if (lookup_expired())
            return 2;
        if (c.key_len == 33 && !c.e.tombstone && c.e.value_len && c.e.value[0] == KIND_COMMIT
            && graph_commit_get(g, g->r0, c.key + 1, &commit) && memcmp(commit.root, main_root, 32)
            && (found = find_tree(g, commit.root, name)) != LOOKUP_ABSENT)
            return found;
    }
    out_put(g->err, "source: no checked local program has the requested code hash\n");
    return 2;
}

/* One credit per cache response. Competing init builds get the ordinary
 * busy reply while this graph snapshot is in use. */
static int64_t cache_reply(
    int64_t channel, uint64_t deadline, int64_t* memory, struct build_link* link) {
    while (build_now() < deadline) {
        uint32_t head = cell_event_head();
        bool     handled = false;
        for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
            const struct sys_event* e = cell_event_peek(i);
            if (!e)
                break;
            if (e->endpoint != (uint64_t)channel) {
                if (compiler_event(e)) {
                    cell_event_remove(i);
                    handled = true;
                    break;
                }
                continue;
            }
            int64_t r = SYS_E_CLOSED;
            if (e->kind == SYS_EVENT_MESSAGE) {
                if (link && e->size == sizeof job.meta.binary && !e->ncaps) {
                    memcpy(job.meta.binary, e->payload, sizeof job.meta.binary);
                    cell_event_remove(i);
                    return 0;
                }
                if (link && e->size == sizeof *link && !e->ncaps) {
                    memcpy(link, e->payload, sizeof *link);
                    cell_event_remove(i);
                    return INIT_E_NOBINARY;
                }
                if (e->size == sizeof r)
                    memcpy(&r, e->payload, sizeof r);
                if (e->size != sizeof r || r > BUILD_BINARY_MAX || e->ncaps != (r > 0 ? 1u : 0u)
                    || (r > 0 && !memory))
                {
                    for (uint32_t c = 0; c < e->ncaps; c++)
                        cell_cap_drop((int64_t)e->caps[c]);
                    r = SYS_E_INVALID;
                } else if (r > 0)
                    *memory = (int64_t)e->caps[0];
            }
            cell_event_remove(i);
            return r;
        }
        if (!handled && cell_wait_after(head, deadline) == SYS_E_FULL)
            return SYS_E_FULL;
    }
    return INIT_E_BUILD;
}

#ifndef LLVM_CONTROL
    #include "apps/source_native.h"
#else
/* Never interpolate graph text into the assembler. Only fixed symbol
 * names and numeric values from init's checked, frozen artifact. */
static void emit_link(struct out* sink, const uint8_t runtime[32], const struct build_link* link) {
    static const char* const names[3] = { "memcmp", "memcpy", "memset" };
    for (uint32_t i = 0; i < 3; i++)
        out_printf(
            sink,
            "__asm__(\".global garden_%s\\n.set garden_%s, 0x%llx\");\n",
            names[i],
            names[i],
            (unsigned long long)link->address[i]);
    for (uint32_t i = 0; i < 4; i++) {
        uint64_t word;
        memcpy(&word, runtime + 8 * i, 8);
        out_printf(
            sink,
            "__asm__(\".global garden_digest%u\\n.set garden_digest%u, 0x%llx\");\n",
            i,
            i,
            (unsigned long long)word);
    }
}
#endif

static int compile_program(
    struct graph*              g,
    const char*                name,
    const struct build_export* x,
    const struct build_link*   link) {
    if (!compiler) {
        out_put(g->err, "source: build port unavailable\n");
        return 2;
    }
    int status;
    build_buffer = graph_emit_buffer(g, BUILD_C_MAX);
    /* Leave a small closure intact for subsequent misses. A full
     * workspace still supports compilation with the normal buffer. */
    if (private_build && memcmp(job_source, (uint8_t[32]){ 0 }, 32)
        && g->m->text_len <= GRAPH_TEXT_MAX - BUILD_C_MAX)
        build_buffer = (uint8_t*)g->m->text + GRAPH_TEXT_MAX - BUILD_C_MAX;
    if (!build_buffer) {
        out_put(g->err, "source: graph workspace is too small for compiler input\n");
        return 2;
    }
#if !defined(LLVM_CONTROL) && !defined(NATIVE_CHECKED)
    uint8_t roots[96];
    if (native_roots(g, name, roots))
        return 2;
#endif
    status = build_files(g);
    if (private_build && lookup_expired())
        goto expired;
    if (status)
        return status;
#if defined(LLVM_CONTROL) || defined(NATIVE_CHECKED)
    struct out sink = { emit_bytes, NULL };
#endif
    unit_size = 0;
#ifndef LLVM_CONTROL
    bool                  runtime = x && x->kind == EXPORT_RUNTIME;
    struct native_request request = { 0 };
    #ifdef NATIVE_CHECKED
    status = native_checked(g, &sink, runtime, name, &request);
    #else
    status = native_frozen(g, name, roots, &request);
    #endif
    if (runtime && !status)
        goto submit;
#else
    if (x && x->kind == EXPORT_RUNTIME) {
        uint32_t isa;
        memcpy(&isa, (const void*)(uintptr_t)(SYS_CELL_ENTRY_IPA + SYS_BINARY_ISA), 4);
        out_printf(&sink, "#define CELL_ISA 0x%x\n", isa);
        status = run_runtime(g->ck, emit_passes, &sink);
        if (status)
            return status;
        goto submit;
    }
    if (link)
        emit_link(&sink, x->runtime, link);
    status = run_program(g->ck, emit_passes, name, 1, &sink);
#endif
    if (status)
        return status;
    uint8_t  actual[32];
    uint32_t declaration = g->ck->defs[g->ck->root].bedrock;
    if (declaration) {
        char digest[65] = { 0 };
        if (str_decode(g->ck, declaration, (uint8_t*)digest, 64) != 64
            || !graph_unhex(digest, job.meta.bedrock))
            return 2;
    }
    build_toolchain(frontend, backend, sdk_digest, actual);
    if (link)
        link_toolchain(actual, x->runtime, actual);
    if (memcmp(actual, job.identity.toolchain, 32)
        || memcmp(g->ck->program_hash[g->ck->root], job.identity.program, 32))
    {
        out_put(g->err, "source: checked program or active SDK changed\n");
        return 2;
    }
    uint32_t targets[BUILD_EDGES_MAX];
    uint32_t count = program_requirements(g->ck, targets, BUILD_EDGES_MAX);
    if (count == UINT32_MAX) {
        out_put(g->err, "source: too many direct program dependencies\n");
        return 2;
    }
    for (uint32_t i = 0; i < count; i++) {
        uint32_t d = targets[i];
        job.edges[i].kind = g->ck->defs[d].binary ? BUILD_CONTENT : BUILD_CODE;
        memcpy(job.edges[i].hash, g->ck->program_hash[d], 32);
    }
    job.meta.count = count;
    if (link && (job.meta.count || declaration)) {
        out_put(
            g->err,
            "source: selected runtimes require a direct app without program dependencies or a "
            "bedrock declaration\n");
        return 2;
    }
submit:
    if (!unit_size || unit_size > BUILD_C_MAX) {
        out_put(g->err, "source: compiler input exceeds build port bounds\n");
        return 2;
    }
    if (private_build && lookup_expired())
        goto expired;
    uint64_t            until = build_now() + BUILD_SECONDS * UINT64_C(1000000000);
    struct build_header h = { BUILD_MAGIC, BUILD_C, ++build_id, unit_size };
    complete = 0;
    const char* failure = wait_compiler(WAIT_INFO, until);
    if (!failure && !h.id)
        failure = "compiler job ID exhausted";
#ifndef LLVM_CONTROL
    if (!failure)
        failure = native_build(&request, x, link, until);
#else
    if (!failure)
        failure = send_unit(&h, sizeof h, until);
    if (!failure)
        failure = send_unit(build_buffer, unit_size, until);
    awaiting_binary = !failure;
    /* The worker enforces the job deadline. Leave one second for its terminal
     * timeout record to traverse the queues before retiring a silent peer. */
    if (awaiting_binary)
        failure = wait_compiler(WAIT_REPLY, until + UINT64_C(1000000000));
#endif
    if (!failure) {
        awaiting_binary = 0;
#ifdef LLVM_CONTROL
        status = service_result();
        if (!status)
#endif
            status = build_result(x);
        complete = 0;
    } else {
#ifdef LLVM_CONTROL
        /* An interrupted job can still have reply bytes in the stream.
         * A full queue that cannot admit them aborts the exchange like a timeout. */
        retire_compiler();
#endif
        out_printf(g->err, "source: %s\n", failure);
        status = 2;
    }
    return status;
expired:
    diagnostic_size = 0;
    out_put(g->err, "source: deadline expired checking the requested program\n");
    return 2;
}

static void answer_hash(const uint8_t digest[32]) {
    char hex[65];
    graph_hex(digest, hex);
    out_printf(&sink_out, "%s\n", hex);
}

static int export_cached(
    struct graph*              g,
    int64_t*                   channel,
    uint64_t                   deadline,
    const struct build_export* x,
    struct build_link*         link) {
    int64_t memory = 0;
    int64_t peer;
    *channel = cell_channel_create(
        1,
        SYS_RIGHT_SEND | SYS_RIGHT_RECV,
        SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_TRANSFER,
        &peer);
    int64_t r = *channel;
    if (r >= 0) {
        cell_msg_recv(*channel, 1);
        r = cell_msg_send(build_jobs, x, sizeof *x, &peer, 1, SYS_MSG_NOW);
        if (r < 0)
            cell_cap_drop(peer);
        else
            r = cache_reply(*channel, deadline, &memory, link);
    }
    if (x->kind == EXPORT_RUNTIME) {
        if (r == 0)
            answer_hash(x->runtime);
        else
            out_printf(g->err, "source: runtime cache refused the build (%lld)\n", (long long)r);
        return r == 0 ? 0 : 2;
    }
    if (link && r == 0) {
        answer_bytes(AGENT_SOURCE_OUT, (const char*)job.meta.binary, 32);
        return 0;
    }
    if (r != INIT_E_NOBINARY) {
        if (r > 0 && r <= BUILD_BINARY_MAX && memory > 0) {
            struct sys_mem_info info;
            const char*         bytes = cell_mem_map(memory, &info);
            if (bytes && (uint64_t)r <= info.size)
                answer_bytes(AGENT_SOURCE_OUT, bytes, (uint32_t)r);
            else
                r = SYS_E_INVALID;
        } else if (r >= 0) {
            r = SYS_E_INVALID;
        }
        if (memory > 0)
            cell_cap_drop(memory);
        if (link && r == SYS_E_UNSUPPORTED)
            out_put(g->err, "source: the program requires a different Bedrock binary\n");
        else if (r < 0)
            out_printf(g->err, "source: cache lookup failed (%lld)\n", (long long)r);
        return r < 0 ? 2 : 0;
    }
    return INIT_E_NOBINARY;
}

static int source_build(
    struct graph* g, const struct source_request* q, const uint8_t* draft, const uint8_t* derived) {
    if (!compiler && !info_ready) {
        out_put(g->err, "source: build port unavailable\n");
        return 2;
    }
    bool         kept = private_build && g->closure_kept && !memcmp(g->read_root, job_source, 32);
    char         found[DEF_STR_MAX];
    struct where snapshot;
    uint8_t      pinned_root[32];
    int          pinned = derived || (q && (q->flags & SOURCE_BUILD_PINNED));
    const char*  name = private_build || pinned ? found : q->name;
    int          status =
        !graph_begin(g) ? 2
        : private_build ? find_build(g, found, kept)
        : pinned
            ? ((derived
                || (graph_unhex(q->where, pinned_root)
                    && share_pinned(g, pinned_root, SHARE_INSTALLED | SHARE_ON_DEMAND)))
                       && share_walk(g, derived ? derived : pinned_root, &closure, found)
                              == SHARE_OK
                   ? 0
                   : 2)
        : draft ? graph_tree_read(g, draft, 0)
        : graph_where_get(g, q->where, &snapshot)
            ? graph_tree_read(g, snapshot.root, 0)
            : 2;
    if (private_build && lookup_expired()) {
        diagnostic_size = 0;
        out_put(g->err, "source: deadline expired checking the requested program\n");
        return graph_end(g, 2);
    }
    if (status) {
        if (pinned)
            out_put(g->err, "source: no verified program pinned at this hash\n");
        return graph_end(g, status);
    }
    if (private_build) {
        status = compile_program(g, name, NULL, NULL);
        if (!status && build_buffer == (uint8_t*)g->m->text + GRAPH_TEXT_MAX - BUILD_C_MAX) {
            memcpy(g->read_root, job_source, 32);
            g->closure_kept = true;
        }
        return graph_end(g, status);
    }

    memset(&job, 0, sizeof job);
    job.meta.version = 2;
    struct build_export x = { 0 };
    struct build_link   addresses = { 0 };
    struct build_link*  link = q->flags & SOURCE_LINK ? &addresses : NULL;
    if (q->flags & SOURCE_RUNTIME) {
        x.kind = EXPORT_RUNTIME;
        status = compile_program(g, NULL, &x, NULL);
        if (status)
            return graph_end(g, status);
        x.size = job.meta.size;
        memcpy(x.runtime, job.meta.binary, 32);
        memcpy(job_bytes, job_binary, x.size);
    } else if (pinned)
        memcpy(job.identity.program, g->ck->program_hash[g->ck->root], 32);
    else if (run_code_hash(g->ck, g->passes, name, job.identity.program))
        return graph_end(g, 2);
    if (!info_ready) {
        const char* failure = wait_compiler(WAIT_INFO, build_now() + UINT64_C(1000000000));
        if (failure) {
            out_printf(g->err, "source: %s\n", failure);
            return graph_end(g, 2);
        }
    }
    build_toolchain(frontend, backend, sdk_digest, job.identity.toolchain);
    if (link && !q->other[0]) {
        x.kind = EXPORT_HASH;
    } else if (link) {
        if (!graph_unhex(q->other, x.runtime)) {
            out_put(g->err, "source: expected a runtime byte hash\n");
            return graph_end(g, 2);
        }
        x.kind = EXPORT_LINK;
        link_toolchain(job.identity.toolchain, x.runtime, job.identity.toolchain);
    }
    memcpy(x.program, job.identity.program, 32);
    int64_t  channel = 0;
    uint64_t deadline = build_now() + BUILD_REQUEST_NS;
    status = export_cached(g, &channel, deadline, &x, link);
    if (status == INIT_E_NOBINARY) {
        status = graph_read_loaded(g, 1);
        if (!status)
            status = compile_program(g, name, &x, x.kind == EXPORT_LINK ? link : NULL);
        if (!status) {
            int64_t r = job_answer(channel, deadline);
            if (!r) {
                cell_msg_recv(channel, 1);
                r = cache_reply(channel, deadline, NULL, NULL);
            }
            if (link && r == SYS_E_UNSUPPORTED) {
                out_put(g->err, "source: the program requires a different Bedrock binary\n");
                status = 2;
            } else if (r < 0) {
                out_printf(g->err, "source: cache commit failed (%lld)\n", (long long)r);
                status = 2;
            } else if (link)
                answer_bytes(AGENT_SOURCE_OUT, (const char*)job.meta.binary, 32);
            else
                answer_bytes(AGENT_SOURCE_OUT, (const char*)job_binary, job.meta.size);
        }
    }
    if (channel > 0) {
        if (status)
            cancel_reply(channel);
        cell_cap_drop(channel);
    }
    return graph_end(g, status);
}

/* Each status read arms one wake. Changes before the next read coalesce.
 * No reply object or capability accompanies this standalone word. */
static void status_changed(void) {
    if (status_watched) {
        uint32_t kind = SOURCE_STATUS_CHANGED;
        status_watched = 0;
        if (cell_msg_send(gateway, &kind, sizeof kind, NULL, 0, 0) < 0)
            fail("sharing status notification");
    }
}

/* A stopped adapter ends its remote conversation. The source store, gateway
 * and installed programs stay available. CLOSED may already be in the CQ. */
static void detach_ap(void) {
    if (!peer_port)
        return;
    closed_ap_port = (uint64_t)peer_port;
    if (cell_cap_drop(peer_port) != 0)
        fail("drop AP endpoint");
    peer_port = 0;
    if (publication != PUB_NONE)
        publication = PUB_FAILED;
    fetch_failed |= ap_pending || peer.fetching;
    ap_pending = credit = 0;
    peer.offering = peer.fetching = 0;
    status_changed();
    SAY("source: AP endpoint closed\n");
}

/* A raw WANT can produce a whole pack without another request. Both
 * publishers must keep receiving while their ports are full. Keep only
 * the unsent suffix in Source's share, one Memory block at a time.
 * Allow twice the inventory for escaping, one block for record lengths,
 * frame headers and control messages, and one partially drained front. */
#define PEER_BLOCKS (2 * SHARE_BYTES / SYS_BLOCK_SIZE + 2)
static struct peer_block {
    int64_t  handle;
    uint8_t* data;
    uint32_t start, end;
} peer_blocks[PEER_BLOCKS];
static uint32_t peer_count;
/* One incoming request at a time. Its terminal reply must not depend
 * on the memory that ran out. A fresh request supersedes the old ID. */
static uint8_t peer_refusal[SHARE_HEADER];

static int queue_peer(const uint8_t* bytes, uint32_t size) {
    struct peer_block* b = peer_count ? &peer_blocks[peer_count - 1] : NULL;
    if (!b || size > SYS_BLOCK_SIZE - b->end) {
        if (peer_count == PEER_BLOCKS)
            return 0;
        int64_t h = cell_mem_create(SYS_BLOCK_SIZE);
        if (h < 0)
            return 0;
        uint8_t* data = cell_mem_map(h, NULL);
        if (!data) {
            if (cell_cap_drop(h) < 0)
                fail("drop unmapped peer output");
            return 0;
        }
        b = &peer_blocks[peer_count++];
        *b = (struct peer_block){ .handle = h, .data = data };
    }
    memcpy(b->data + b->end, bytes, size);
    b->end += size;
    return 1;
}

static void drain_peer(void) {
    while (peer_count) {
        struct peer_block* b = &peer_blocks[0];
        uint32_t           n = b->end - b->start;
        if (n > SYS_MSG_MAX)
            n = SYS_MSG_MAX;
        /* MSG_SEND only accepts a payload in cell RAM. */
        uint8_t bytes[SYS_MSG_MAX];
        memcpy(bytes, b->data + b->start, n);
        int64_t r = cell_msg_send(peer_port, bytes, n, NULL, 0, SYS_MSG_NOW | SYS_MSG_ROOM);
        if (r == SYS_E_AGAIN)
            return;
        if (r != 0)
            fail("drain peer output");
        b->start += n;
        if (b->start == b->end) {
            if (cell_cap_drop(b->handle) < 0)
                fail("drop peer output");
            peer_count--;
            memmove(peer_blocks, peer_blocks + 1, peer_count * sizeof *b);
        }
    }
    if (peer_refusal[0]) {
        uint8_t  wire[SHARE_WIRE_MAX];
        uint32_t n = share_encode(peer_refusal, sizeof peer_refusal, wire);
        int64_t  r = cell_msg_send(peer_port, wire, n, NULL, 0, SYS_MSG_NOW | SYS_MSG_ROOM);
        if (r == SYS_E_AGAIN)
            return;
        if (r != 0)
            fail("send peer refusal");
        peer_refusal[0] = 0;
    }
}

static int peer_event(const struct sys_event* e) {
    if (!ap_link && peer_port && e->kind == SYS_EVENT_ROOM
        && (!e->endpoint || e->endpoint == (uint64_t)peer_port))
    {
        drain_peer();
        return 1;
    }
    if (!ap_link || (e->kind != SYS_EVENT_TAKEN && e->kind != SYS_EVENT_CLOSED))
        return 0;
    if (closed_ap_port && e->endpoint == closed_ap_port)
        return 1;
    if (!peer_port || e->endpoint != (uint64_t)peer_port)
        return 0;
    if (e->kind == SYS_EVENT_CLOSED)
        detach_ap();
    return 1;
}

static int send_fragment(const uint8_t* wire, uint32_t n) {
    /* Retry a full queue until the deadline, then close a stalled conversation. */
    uint64_t deadline = cell_ticks() + 5 * cell_ticks_per_second();
    int64_t  r;
    do {
        r = cell_msg_send(peer_port, wire, n, NULL, 0, 0);
    } while (r == SYS_E_FULL && cell_ticks() < deadline);
    return r >= 0;
}

/* Each send either completes or enters the Channel's bounded pending queue.
 * A saturated or closed channel abandons the conversation on both ends. */
static int send_ap(uint8_t op, const uint8_t* bytes, uint32_t n) {
    uint8_t wire[3 + SHARE_FRAME];
    if (n > SHARE_FRAME || !peer_port)
        return 0;
    wire[0] = (uint8_t)((1 + n) >> 8);
    wire[1] = (uint8_t)(1 + n);
    wire[2] = op;
    if (n)
        memcpy(wire + 3, bytes, n);
    uint32_t first = n + 3 > SYS_MSG_MAX ? SYS_MSG_MAX : n + 3;
    if (send_fragment(wire, first)) {
        if (first == n + 3)
            return 1;
        wire[first - 1] = 0xff;
        if (send_fragment(wire + first - 1, n + 4 - first))
            return 1;
    }
    detach_ap();
    return 0;
}

/* Ordered entries must survive unrelated graph requests between frames.
 * Each direction owns only its inventory, plus one record on receive. */
static int64_t share_mem[SHARE_RECORD + 1];

static void release_buffer(enum share_buffer which) {
    if (share_mem[which] > 0 && cell_cap_drop(share_mem[which]) != 0)
        fail("drop source transfer buffer");
    share_mem[which] = 0;
}

static void* reserve_buffer(void* arg, enum share_buffer which, uint32_t size) {
    (void)arg;
    release_buffer(which);
    int64_t h = cell_mem_create((size + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1));
    share_mem[which] = h;
    void* data = h < 0 ? NULL : cell_mem_map(h, NULL);
    if (!data) {
        release_buffer(which);
        out_printf(&sink_err, "source: no room for %u transfer bytes\n", size);
    }
    return data;
}

static int send_peer(void* arg, const uint8_t* frame, uint32_t size) {
    (void)arg;
    if (ap_link)
        return send_ap(AP_RECORD, frame, size);
    uint8_t  wire[SHARE_WIRE_MAX];
    uint32_t n = share_encode(frame, size, wire);
    uint32_t i = 0;
    while (!peer_count && !peer_refusal[0] && i < n) {
        uint32_t step = n - i > SYS_MSG_MAX ? SYS_MSG_MAX : n - i;
        int64_t  r = cell_msg_send(peer_port, wire + i, step, NULL, 0, SYS_MSG_NOW | SYS_MSG_ROOM);
        if (r == SYS_E_AGAIN)
            break;
        if (r != 0)
            return 0;
        i += step;
    }
    if (i == n)
        return n != 0;
    if (!peer_refusal[0] && queue_peer(wire + i, n - i))
        return 1;
    /* A GET or WANT fails our own fetch locally. For a response,
     * finish the remote fetch after the queued prefix. The opening
     * delimiter of REFUSED also discards an incomplete frame. */
    if (frame[1] != SHARE_GET && frame[1] != SHARE_WANT) {
        memcpy(peer_refusal, frame, SHARE_HEADER);
        peer_refusal[1] = SHARE_REFUSED;
    }
    return 0;
}

/* ---- the store ---------------------------------------------------------- */

/* A graph operation can commit several KV transactions before it
 * settles the Space. A later refusal must roll all of them back. */
static int64_t prepare_error;
static int     prepared;

static int64_t store_prepare(const void* block) {
    if (!prepare_error) {
        prepare_error = cell_space_prepare(block);
        if (!prepare_error)
            prepared = 1;
    }
    return prepare_error;
}

/* Undo a refused settlement. Compaction can clear every page of an old
 * tree, so recover its data and meta from the last committed revision.
 * Pin one block at a time, and leave clean blocks clean. */
static void store_restore(void) {
    graph.closure_kept = false;
    prepare_error = 0;
    struct kv* s = graph.s;
    int64_t    ro = cell_cap_clone(store, SYS_RIGHT_READ);
    if (ro < 0)
        fail("cannot read the committed source store");
    for (uint32_t b = 0; b < s->blocks; b++) {
        uint64_t va = cell_space_reserve(ro, 1);
        if (!va || cell_space_snapshot_at(ro, b, 1, va, NULL) < 0)
            fail("cannot map the committed source store");
        uint8_t*    live = s->base + (uint64_t)b * KV_BLOCK_SIZE;
        const void* old = (const void*)(uintptr_t)va;
        if (memcmp(live, old, KV_BLOCK_SIZE))
            memcpy(live, old, KV_BLOCK_SIZE);
        cell_space_unmap(ro);
    }
    if (cell_cap_drop(ro) < 0 || kv_open(s, s->base, s->blocks, s->capacity, 1, store) < 0)
        fail("cannot reopen the committed source store");
    s->prepare = store_prepare;
    /* Copying the old bytes back leaves the admitted edits charged.
     * Settle only the restored graph. Like any unchanged write this
     * advances the Space generation, without changing its source hash. */
    if (prepared && cell_commit(&store, 1, 0) < 0)
        fail("cannot release the restored source store");
    prepared = 0;
}

/* After an operation that changed the store: the compaction rule, then
 * the space committed with SYNC. 0, or 2 said. */
static int store_settle(const struct kv_stat* before) {
    if (prepare_error) {
        int64_t r = prepare_error;
        graph.changed = 0;
        store_restore();
        out_printf(&sink_err, "source: the store refused write preparation (%lld)\n", (long long)r);
        return 2;
    }
    if (!graph.changed && !prepared) {
        return 0;
    }
    graph.changed = 0;
    struct kv_stat after;
    kv_stat(graph.s, &after);
    int took = after.blocks > before->blocks || after.free_blocks < before->free_blocks;
    if (took && after.blocks >= COMPACT_AT) {
        int64_t r = kv_compact(graph.s);
        if (r < 0) {
            store_restore();
            out_printf(&sink_err, "source: the store's compaction failed (%lld)\n", (long long)r);
            return 2;
        }
    }
    int64_t c = cell_commit(&store, 1, SYS_COMMIT_SYNC);
    if (c < 0) {
        store_restore();
        out_printf(&sink_err, "source: the store's commit failed (%lld)\n", (long long)c);
        return 2;
    }
    prepared = 0;
    return 0;
}

/* The live pins own the checked blob inventory and, for a named argument,
 * the facts for SOURCE_HASH. No workspace pointers survive a graph operation.
 * Only the store decides which roots are pinned and how they may be used. */
struct live_pin {
    uint8_t                root[32], declaration[32];
    struct sys_program_key key;
    char                   argument[DEF_STR_MAX];
    struct share_assets    assets;
};
static struct live_pin pins[SHARE_PINS_MAX];
static uint32_t        pin_count;

static struct live_pin* find_pin(const uint8_t root[32]) {
    for (uint32_t i = 0; i < pin_count; i++)
        if (!memcmp(pins[i].root, root, 32))
            return &pins[i];
    return NULL;
}

static void forget_pin(const uint8_t root[32]) {
    struct live_pin* pin = find_pin(root);
    if (pin) {
        *pin = pins[--pin_count];
        memset(&pins[pin_count], 0, sizeof *pin);
    }
}

/* The named type of a program's argument, by its name alone, or zero.
 * Only the resolved parameter token identifies the declaration. The code
 * hash can be the same for two different named types. */
static uint32_t argument_type(const struct graph* g, uint32_t f, char name[DEF_STR_MAX]) {
    struct checker*    ck = g->ck;
    const struct node* fn = &g->u.nodes[ck->defs[f].node];
    if (program_arg(ck, f) == TY_ERR || !fn->a || !g->u.nodes[fn->a].a)
        return 0;
    const struct node* type = &g->u.nodes[g->u.nodes[fn->a].a];
    if (type->kind != N_TNAME)
        return 0;
    uint32_t d = g->u.tok_def[type->tok];
    if (!d || ck->defs[d].kind != D_TYPE || ck->defs[d].nvars)
        return 0;
    def_str(ck, d, name);
    return names_full(ck, name) == d ? d : 0;
}

/* A settled install supplies the assets from its own checked model.
 * On restart the caller checks the pin in its snapshot first and passes
 * NULL to rebuild the facts once, usually during the first hold refresh. */
static const struct live_pin* checked_pin(
    const uint8_t root[32], const struct share_assets* assets) {
    struct live_pin* pin = find_pin(root);
    if (pin)
        return pin;
    if (!assets) {
        char name[DEF_STR_MAX];
        if (share_snapshot(&graph, root, &closure, name) != SHARE_OK)
            return NULL;
        assets = &closure.assets;
    }
    cell_assert(pin_count < SHARE_PINS_MAX);
    pin = &pins[pin_count++];
    memset(pin, 0, sizeof *pin);
    memcpy(pin->root, root, 32);
    pin->assets = *assets;
    if (!graph.ck->root)
        return pin; /* Constants and namespaces can hold assets without a launch contract. */

    struct checker* ck = graph.ck;
    char            name[DEF_STR_MAX];
    if (!argument_type(&graph, ck->root, name))
        return pin;
    const uint8_t* identity = graph_model_source(&graph, name);
    if (!identity)
        return pin;
    uint32_t t = type_plain(ck, program_arg(ck, ck->root));
    if (hash_boot_type((struct hasher*)(void*)graph.passes, ck, t, pin->key.boot) != HASH_OK)
        return pin;
    memcpy(pin->argument, name, strlen(name) + 1);
    memcpy(pin->key.code, ck->program_hash[ck->root], 32);
    memcpy(pin->declaration, identity, 32);
    return pin;
}

/* Bound identities include the declaration's full name. A structural
 * argument digest, or a code hash obtained from the caller, cannot
 * establish this choice. Only the current store snapshot grants use. */
static int64_t selected_entry(const struct build_choice* choice, struct sys_program_key* key) {
    struct graph* g = &graph;
    if (!graph_begin(g))
        return graph_end(g, INIT_E_BUILD);
    if (!share_pinned(g, choice->source, SHARE_INSTALLED | SHARE_ON_DEMAND))
        return graph_end(g, INIT_E_NOSOURCE);
    bool                   fresh = !find_pin(choice->source);
    const struct live_pin* p = checked_pin(choice->source, NULL);
    if (!p)
        return graph_end(g, INIT_E_BUILD);
    if (!p->argument[0] || memcmp(p->declaration, choice->declaration, 32))
        return graph_end(g, SYS_E_INVALID);
    *key = p->key;
    if (fresh) {
        memcpy(g->read_root, p->root, 32);
        g->closure_kept = true;
    }
    return graph_end(g, 0);
}

static int receive_peer(void* arg, const uint8_t* frame, uint32_t size) {
    (void)arg;
    struct kv*     s = graph.s;
    struct kv_stat before;
    kv_stat(s, &before);
    uint64_t fetching = peer.fetching;
    uint32_t previous = peer.objects;
    uint32_t bytes = peer.bytes;
    receiving = fetching != 0;
    if (receiving)
        fetch_error_size = 0;
    enum share_frame_result result = share_frame(&peer, frame, size);
    if (store_settle(&before) != 0) {
        peer.fetching = 0;
        peer.objects = previous;
        peer.bytes = bytes;
        result = SHARE_INVALID;
    }
    receiving = 0;
    int ok = result != SHARE_INVALID;
    if (result == SHARE_RECEIVED)
        elapsed = (cell_ticks() - started) * 1000000 / cell_ticks_per_second();
    if (fetching && (!peer.fetching || previous != peer.objects || bytes != peer.bytes))
        status_changed();
    if (fetching && !peer.fetching) {
        ap_pending = 0;
        fetch_failed = !ok || frame[1] == SHARE_REFUSED;
        if (!fetch_failed)
            checked_pin(peer.root, &peer.receive.assets);
        out_printf(
            &sink_out,
            "source: fetch %s, %u objects, %u bytes, %llu us\n",
            fetch_failed ? "failed" : "complete",
            peer.objects,
            peer.bytes,
            (unsigned long long)elapsed);
    } else if (!ok)
        SAY("source: refused peer frame\n");
    return ok;
}

/* Preserve each channel message boundary while the gateway reads a PART. */
static void defer_peer(const struct sys_event* e) {
    if (!credit || deferred_size >= 0 || e->size > sizeof deferred)
        fail("peer bytes exceeded outstanding credit");
    memcpy(deferred, e->payload, e->size);
    deferred_size = (int32_t)e->size;
    credit = 0;
}

static void ap_feed(const uint8_t* bytes, uint32_t size) {
    static uint8_t  message[1 + SHARE_FRAME];
    static uint32_t need, used;
    if (!size)
        goto invalid;
    if (bytes[0] == 0xff) {
        if (!need || size - 1 != need - used)
            goto invalid;
        memcpy(message + used, bytes + 1, size - 1);
    } else {
        if (size < 3)
            goto invalid;
        need = (uint32_t)bytes[0] * 256 + bytes[1];
        used = size - 2;
        if (need > sizeof message || used > need || (used < need && size != SYS_MSG_MAX))
            goto invalid;
        memcpy(message, bytes + 2, used);
        if (used < need)
            return;
    }
    uint32_t n = need;
    need = used = 0;
    if (message[0] == AP_RECORD && n >= 1 + SHARE_HEADER) {
        if (!receive_peer(NULL, message + 1, n - 1)
            && (message[2] == SHARE_GET || message[2] == SHARE_WANT))
        {
            message[2] = SHARE_REFUSED;
            (void)send_ap(AP_RECORD, message + 1, SHARE_HEADER);
        }
    } else if ((message[0] == AP_READY || message[0] == AP_FAILED) && n == 9) {
        if (memcmp(&ap_attempt, message + 1, sizeof ap_attempt))
            return;
        status_changed();
        if (publication != PUB_NONE) {
            publication = message[0] == AP_READY ? PUB_SERVING : PUB_FAILED;
        } else if (ap_pending) {
            if (message[0] == AP_READY) {
                uint8_t root[32];
                memcpy(root, peer.root, sizeof root);
                /* A reconnect begins a fresh wire conversation within the
                 * same Add. Keep the time of its last accepted progress. */
                if (share_fetch(&peer, cell_ticks(), root))
                    return;
            }
            ap_pending = 0;
            fetch_failed = 1;
            peer.fetching = 0;
        }
    } else if (message[0] == AP_GAP && n == 1) {
        if (publication == PUB_SERVING) {
            publication = PUB_WAITING;
            status_changed();
        }
        peer.offering = peer.fetching = 0;
    } else
        goto invalid;
    return;
invalid:
    need = used = 0;
    detach_ap();
}

/* The store made a graph's when it is new, else checked as one: before the
 * first wait, in which the runtime may apply a batch of the replicator's,
 * which into an empty root 0 would leave no way to fork root 1 from it. */
static void store_open(void) {
    struct kv* s = cell_store();
    s->prepare = store_prepare;
    store = cell_store_handle();
#ifdef LLVM_CONTROL
    emit_passes = cell_pool_run(
        (uint32_t)((run_pass_bytes(RUN_BUILD) + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE));
    if (!emit_passes)
        fail("no room for the emitter");
#endif
    uint32_t pages = (uint32_t)((graph_work_start() + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE);
    char*    work = cell_pool_run(pages);
    if (!work || (uintptr_t)work + graph_work_bytes() > SYS_BOOT_BLOCK_IPA)
        fail("no room for graph workspace");
    work_end = (uintptr_t)work + (uintptr_t)pages * SYS_PAGE_SIZE;
    graph_attach(&graph, s, work, kvt_now_ms(cell_time()), &sink_out, &sink_err);
    graph.grow = grow_work;
    int64_t one = kv_begin_read(s, 1);
    int     fresh = one == KV_E_INVALID;
    if (one >= 0) {
        kv_end_read(s, one);
    }
    if (fresh) {
        int64_t          zero = kv_begin_read(s, 0);
        struct kv_cursor c;
        int              empty = zero >= 0 && kv_seek(s, zero, &c, NULL, 0) == KV_E_NOTFOUND;
        if (zero >= 0) {
            kv_end_read(s, zero);
        }
        if (!empty) {
            fail("the default store holds a root 0 and no root 1: it is no source graph's");
        }
        uint8_t  key[SHA256_SIZE];
        uint64_t replica = 0;
        cell_store_tree_key(key, &replica);
        struct kv_stat before;
        kv_stat(s, &before);
        if (graph_make(&graph, key, replica) != 0 || store_settle(&before) != 0) {
            fail("the new source graph");
        }
        SAY("source: a new source graph in the default store\n");
    } else if (graph_valid(&graph) != 0) {
        fail("the default store is no source graph's");
    }
}

/* ---- the requests ------------------------------------------------------- */

/* Whether the field of size bytes is a NUL-terminated name, of 1 to max
 * bytes or, when not required, none, with zeros after its NUL. */
static int field(const char* f, uint32_t size, uint32_t max, int required) {
    uint32_t n = 0;
    while (n < size && f[n] != 0) {
        n++;
    }
    if (n == size || n > max || (required && n == 0)) {
        return 0;
    }
    for (uint32_t i = n; i < size; i++) {
        if (f[i] != 0) {
            return 0;
        }
    }
    return 1;
}

/* What each kind uses (cell/source.h): bits of the fields and its flags. */
#define F_SESSION 0x01u
#define F_WHERE   0x02u
#define F_NAME    0x04u /* required */
#define F_NAME0   0x08u /* may be empty */
#define F_OTHER   0x10u /* required */
#define F_OTHERF  0x20u /* with the kind's flag */
#define F_AUTHOR  0x40u /* may be empty, 255 bytes */
#define F_TEXT    0x80u

static const uint16_t uses[SOURCE_KINDS + 1] = {
    [SOURCE_OPEN] = F_SESSION | F_WHERE,
    [SOURCE_SESSIONS] = 0,
    [SOURCE_ABORT] = F_SESSION,
    [SOURCE_PUT] = F_SESSION | F_NAME0 | F_OTHERF | F_TEXT,
    [SOURCE_REPLACE_ALL] = F_SESSION | F_NAME0 | F_TEXT,
    [SOURCE_DELETE] = F_SESSION | F_NAME,
    [SOURCE_MOVE] = F_SESSION | F_NAME | F_OTHER,
    [SOURCE_PLACE] = F_SESSION | F_NAME | F_OTHERF,
    [SOURCE_IMPORT] = F_SESSION | F_TEXT,
    [SOURCE_DERIVE] = F_NAME | F_TEXT,
    [SOURCE_REVIEW] = F_TEXT,
    [SOURCE_COMMIT] = F_SESSION | F_AUTHOR | F_TEXT,
    [SOURCE_MERGE] = F_WHERE | F_OTHER,
    [SOURCE_CONFLICTS] = F_SESSION,
    [SOURCE_SHOW] = F_WHERE | F_NAME,
    [SOURCE_LIST] = F_WHERE | F_NAME0,
    [SOURCE_FIND] = F_WHERE | F_NAME,
    [SOURCE_CHECK] = F_WHERE,
    [SOURCE_BUILD] = F_WHERE | F_NAME,
    [SOURCE_HASH] = F_WHERE | F_NAME0,
    [SOURCE_LOG] = F_WHERE,
    [SOURCE_DIFF] = F_WHERE | F_OTHER,
    [SOURCE_EXPORT] = F_WHERE,
    [SOURCE_PUBLISH] = F_WHERE,
    [SOURCE_ADD] = F_WHERE,
    [SOURCE_ON_DEMAND] = F_WHERE,
    [SOURCE_EXPORT_RANGE] = F_WHERE,
    [SOURCE_STATUS] = F_WHERE,
    [SOURCE_PREVIEW] = F_WHERE,
    [SOURCE_DROP] = F_WHERE,
    [SOURCE_PIN_TREE] = F_WHERE,
    [SOURCE_BLOB_PUT] = F_TEXT,
    [SOURCE_BLOB_READ] = F_WHERE | F_TEXT,
};

static int zero(const void* p, uint32_t n) {
    const uint8_t* b = p;
    for (uint32_t i = 0; i < n; i++) {
        if (b[i] != 0) {
            return 0;
        }
    }
    return 1;
}

/* Every field of q as its kind says (cell/source.h): 1, or 0. */
static int request_fields(const struct source_request* q) {
    if (q->kind == 0 || q->kind > SOURCE_KINDS) {
        return 0;
    }
    if (q->columns != 0
        && (q->kind != SOURCE_SHOW || q->columns < SOURCE_COLUMNS_MIN
            || q->columns > SOURCE_COLUMNS_MAX))
    {
        return 0; /* a width is SHOW's alone, and one lang lays text out at */
    }
    uint16_t u = uses[q->kind];
    uint32_t flags =
        q->kind == SOURCE_PUT || q->kind == SOURCE_PLACE     ? SOURCE_AFTER
        : q->kind == SOURCE_FIND                             ? SOURCE_REFS
        : q->kind == SOURCE_LOG                              ? SOURCE_HEAD
        : q->kind == SOURCE_DERIVE                           ? SOURCE_CHUNK | SOURCE_LINK
        : q->kind == SOURCE_REVIEW                           ? SOURCE_CHUNK
        : q->kind == SOURCE_IMPORT                           ? SOURCE_BASE | SOURCE_CHUNK
        : q->kind == SOURCE_PUBLISH                          ? SOURCE_EXPORT_PUBLIC
        : q->kind == SOURCE_ON_DEMAND                        ? SOURCE_ONE_VERSION
        : q->kind == SOURCE_BUILD                            ? SOURCE_IF_ROOT | SOURCE_LINK
        : q->kind == SOURCE_EXPORT                           ? SOURCE_EXPORT_TEXT | SOURCE_IF_ROOT
        : q->kind == SOURCE_COMMIT || q->kind == SOURCE_SHOW ? SOURCE_IF_ROOT
        : q->kind == SOURCE_MERGE
            ? SOURCE_SESSION
            : 0;
    if (q->kind == SOURCE_HASH && q->flags == SOURCE_BUILD_PINNED) {
        flags = SOURCE_BUILD_PINNED;
        u = F_WHERE | F_NAME;
    }
    if (q->kind == SOURCE_BUILD) {
        if (q->flags == (SOURCE_LINK | SOURCE_IF_SESSION)) {
            flags = SOURCE_LINK | SOURCE_IF_SESSION;
        } else if (q->flags & SOURCE_RUNTIME) {
            flags = SOURCE_RUNTIME | SOURCE_IF_ROOT;
            u = F_WHERE;
        } else if (q->flags & SOURCE_BUILD_PINNED) {
            flags = SOURCE_BUILD_PINNED | SOURCE_LINK;
            u = F_WHERE;
        } else if ((q->flags & SOURCE_LINK) && q->other[0]) {
            u |= F_OTHER;
        }
    }
    if (q->kind == SOURCE_SHOW && (q->flags & SOURCE_NAMESPACE)) {
        if (q->columns)
            return 0;
        flags |= SOURCE_NAMESPACE;
        u = F_WHERE | F_NAME0;
        if (q->flags == (SOURCE_NAMESPACE | SOURCE_TREE)) {
            flags = SOURCE_NAMESPACE | SOURCE_TREE;
            u = F_NAME0;
        }
    }
    if (q->kind == SOURCE_OPEN)
        flags = SOURCE_RESUME;
    if (q->flags == SOURCE_BASE && (q->kind == SOURCE_LIST || q->kind == SOURCE_OPEN)) {
        flags = SOURCE_BASE;
        if (q->kind != SOURCE_OPEN)
            u = F_NAME0;
    }
    if (q->kind == SOURCE_SHOW && (q->flags & SOURCE_DEFINITION)) {
        if (q->columns)
            return 0;
        flags = SOURCE_DEFINITION;
        if (q->flags == (SOURCE_BASE | SOURCE_DEFINITION)) {
            flags |= SOURCE_BASE;
            u = F_NAME0;
        }
    }
    if (q->kind == SOURCE_PUT && q->flags == (SOURCE_DEFINITION | SOURCE_IF_SESSION)) {
        flags = SOURCE_DEFINITION;
        u = F_SESSION | F_NAME | F_TEXT;
    }
    if (q->kind == SOURCE_DIFF && (q->flags & SOURCE_IF_SESSION)) {
        flags = SOURCE_IF_SESSION;
        u = F_SESSION | F_WHERE;
    }
    if (q->kind == SOURCE_SHOW || q->kind == SOURCE_LIST || q->kind == SOURCE_PUT
        || q->kind == SOURCE_REPLACE_ALL || q->kind == SOURCE_IMPORT || q->kind == SOURCE_CHECK
        || q->kind == SOURCE_COMMIT || q->kind == SOURCE_HASH || q->kind == SOURCE_ABORT)
    {
        flags |= SOURCE_IF_SESSION;
    }
    if (q->flags & SOURCE_IF_SESSION) {
        if (q->flags & (SOURCE_IF_ROOT | SOURCE_BASE))
            return 0;
        u |= F_SESSION | F_WHERE;
    }
    int has_other = (u & F_OTHER) != 0 || ((u & F_OTHERF) != 0 && (q->flags & SOURCE_AFTER) != 0);
    int has_session = (u & F_SESSION) != 0 || (q->kind == SOURCE_SESSIONS && q->session[0])
                   || (q->kind == SOURCE_MERGE && (q->flags & SOURCE_SESSION) != 0);
    return (q->flags & ~flags) == 0 && ((u & F_TEXT) != 0 || q->text == 0)
        && q->text <= SOURCE_TEXT_MAX
        && (q->kind == SOURCE_DERIVE || q->kind == SOURCE_REVIEW
            || (q->flags & (SOURCE_BASE | SOURCE_IF_ROOT | SOURCE_IF_SESSION | SOURCE_TREE)) != 0)
               == !zero(q->base, sizeof q->base)
        && field(q->session, sizeof q->session, GRAPH_NAME_MAX, has_session)
        && (has_session || q->session[0] == 0)
        && field(q->where, sizeof q->where, 64, (u & F_WHERE) != 0)
        && ((u & F_WHERE) != 0 || q->where[0] == 0)
        && field(q->name, sizeof q->name, SOURCE_NAME_SIZE - 8, (u & F_NAME) != 0)
        && ((u & (F_NAME | F_NAME0)) != 0 || q->name[0] == 0)
        && field(
               q->other,
               sizeof q->other,
               (u & F_AUTHOR) ? GRAPH_AUTHOR_MAX : SOURCE_NAME_SIZE - 8,
               has_other)
        && (has_other || (u & F_AUTHOR) != 0 || q->other[0] == 0);
}

#include "apps/source_assets.h"

/* Resolve S independently of the cache lookup by P. share_walk verifies every
 * object by its source hash, even when the editable name has since moved. */
static int local_root(const uint8_t source[32], struct build_root* root) {
    struct graph*     g = &graph;
    char              name[DEF_STR_MAX];
    enum share_result result = graph_begin(g) ? share_walk(g, source, &closure, name) : SHARE_ERROR;
    if (result != SHARE_OK)
        return graph_end(g, result == SHARE_MISSING ? INIT_E_NOSOURCE : INIT_E_BUILD);
    struct checker*   ck = g->ck;
    const struct def* f = &ck->defs[ck->root];
    uint32_t          arg = program_arg(ck, ck->root);
    if (!f->bedrock || arg == TY_ERR)
        return graph_end(g, INIT_E_BUILD);
    /* Match the same structural boot hash the emitter puts in the trailer.
     * Only the checked type selects a handshake. Init pins both images. */
    static const uint8_t startup[32] = {
        0x93, 0x30, 0x3a, 0x25, 0xb7, 0x2a, 0x00, 0xac, 0xc0, 0x7c, 0xef,
        0xfe, 0xed, 0x9a, 0x80, 0xc6, 0x33, 0xa4, 0x1b, 0x9c, 0x17, 0xc6,
        0xec, 0x69, 0x57, 0x50, 0xf3, 0x8b, 0x08, 0x7b, 0xd1, 0x78
    };
    root->offline = ck->types[arg].kind != TY_WCHAN || ck->types[arg].a != TY_INT;
    if (root->offline) {
        uint8_t boot[32];
        if (hash_boot_type((struct hasher*)(void*)g->passes, ck, type_plain(ck, arg), boot)
                != HASH_OK
            || memcmp(boot, startup, sizeof boot))
            return graph_end(g, INIT_E_BUILD);
    }
    memcpy(root->code, ck->program_hash[ck->root], 32);
    int pending = share_pending_root(g, source);
    graph_end(g, 0);
    if (!pending)
        return 0;
    if ((peer.fetching || ap_pending) && !memcmp(peer.root, source, sizeof peer.root))
        return SYS_E_BUSY; /* Add owns the install, including across an AP reconnect. */

    /* The last PACK can be durable even if END never arrived. Finish the
     * same verified local install as Add before allowing this cache to build. */
    struct kv_stat before;
    kv_stat(g->s, &before);
    install_deadline = build_now() + BUILD_RECEIPT_SECONDS * UINT64_C(1000000000);
    result = share_pin(g, source, SHARE_INSTALLED, &closure);
    install_deadline = 0;
    if (store_settle(&before) != 0)
        return INIT_E_SOURCEPIN;
    if (result == SHARE_MISSING)
        return INIT_E_NOSOURCE;
    if (result != SHARE_OK)
        return INIT_E_SOURCEPIN;
    checked_pin(source, &closure.assets);
    if (!memcmp(peer.root, source, sizeof peer.root))
        fetch_failed = 0;
    status_changed();
    return 0;
}

/* IMPORT's loader: the files of the text (struct source_file each, then
 * the path, the bytes and zeros to 8) made a unit's, each namespace by
 * its path as lang/dir.c makes one of a directory's: a directory is a
 * namespace that holds namespaces, a.g the file of namespace a, and the
 * root's prelude.g the root's own. 1, or 0 said. */
struct files {
    const uint8_t* at;
    uint32_t       len;
};

/* Both the mirror and a selected directory use source_file frames. */
static int next_file(
    struct files* f, struct source_file* h, char path[SOURCE_PATH_MAX + 1], const char** bytes) {
    if (f->len < sizeof *h)
        return 0;
    memcpy(h, f->at, sizeof *h);
    f->at += sizeof *h;
    f->len -= sizeof *h;
    if (!h->path_len || h->path_len > SOURCE_PATH_MAX || h->path_len > f->len
        || h->len > f->len - h->path_len || memchr(f->at, 0, h->path_len))
        return 0;
    memcpy(path, f->at, h->path_len);
    path[h->path_len] = 0;
    *bytes = (const char*)f->at + h->path_len;
    uint32_t n = (h->path_len + h->len + 7u) & ~7u;
    if (n > f->len)
        n = f->len; /* IMPORT permits missing final padding. */
    f->at += n;
    f->len -= n;
    return 1;
}

static int files_load(struct unit* u, void* arg) {
    struct files f = *(const struct files*)arg;
    tree_begin(u);
    while (f.len) {
        struct source_file h;
        char               path[SOURCE_PATH_MAX + 1];
        const char*        bytes;
        if (!next_file(&f, &h, path, &bytes)) {
            out_put(u->err, "lang: the import's files are not a struct source_file each\n");
            return 0;
        }
        int      binary = h.path_len > 9 && !memcmp(path + h.path_len - 9, ".binary.g", 9);
        uint32_t ns = NS_ROOT;
        uint32_t start = 0;
        for (uint32_t i = 0; i <= h.path_len; i++) {
            if (i < h.path_len && path[i] != '/') {
                continue;
            }
            uint32_t n = i - start;
            int      last = i == h.path_len;
            if (n == 0 || path[start] == '.'
                || (last && !binary && (n < 3 || memcmp(path + i - 2, ".g", 2) != 0)))
            {
                out_printf(u->err, "lang: %s: not a path of a tree's file\n", path);
                return 0;
            }
            if (!last) {
                ns = tree_ns(u, ns, path + start, n, path);
                if (ns == 0) {
                    return 0;
                }
                u->nss[ns].dir = 1;
            } else if (binary) {
                if (n <= 9 || !tree_binary(u, ns, path + start, n - 9, bytes, h.len, path))
                    return 0;
            } else if (!(ns == NS_ROOT && n == 9 && memcmp(path + start, "prelude.g", 9) == 0)) {
                ns = tree_ns(u, ns, path + start, n - 2, path);
                if (ns == 0) {
                    return 0;
                }
            }
            start = i + 1;
        }
        if (binary)
            continue;
        /* a directory holds one file a namespace, and so does a text */
        for (uint32_t i = 0; i < u->file_count; i++) {
            if (u->files[i].ns == ns) {
                out_printf(u->err, "lang: %s: a second file of one namespace\n", path);
                return 0;
            }
        }
        uint32_t room = 0;
        char*    at = tree_room(u, &room);
        if (at == NULL || h.len > room) {
            out_printf(u->err, "lang: %s: more than the unit's text holds\n", path);
            return 0;
        }
        memcpy(at, bytes, h.len);
        if (tree_file(u, ns, path, h.len) == NULL) {
            return 0;
        }
    }
    return 1;
}

/* EXPORT's files: FILE records, a file longer than one in several of its
 * path. */
static int export_file(void* arg, const char* path, const char* bytes, uint32_t len) {
    (void)arg;
    uint32_t path_len = (uint32_t)strlen(path);
    uint32_t head = (uint32_t)sizeof(struct source_file) + path_len;
    uint32_t done = 0;
    do { /* Bound: every turn takes some of the bytes, or the last none */
        record_open(AGENT_SOURCE_FILE, head + (len - done != 0 ? 1u : 0u));
        uint32_t           room = SOURCE_REPLY_SIZE - answered - head;
        uint32_t           n = len - done < room ? len - done : room;
        struct source_file h = { .path_len = path_len, .len = n };
        record_grow(&h, sizeof h);
        record_grow(path, path_len);
        record_grow(bytes + done, n);
        open_type = 0; /* a file's record is never extended */
        done += n;
    } while (done < len);
    return 0;
}

static int shared_source(const struct source_request* q) {
    struct graph* g = &graph;
    uint8_t       root[32];
    if (!graph_unhex(q->where, root)) {
        out_put(g->err, "source: expected a full source hash\n");
        return 2;
    }
    struct kv_stat before;
    kv_stat(g->s, &before);
    if (q->kind == SOURCE_PUBLISH) {
        export_public = (q->flags & SOURCE_EXPORT_PUBLIC) != 0;
        enum share_result result = share_pin(g, root, SHARE_PUBLISHED, &closure);
        export_public = 0;
        if (result != SHARE_OK || store_settle(&before) != 0)
            return 2;
        checked_pin(root, &closure.assets);
        memcpy(publish_root, root, 32);
        publication = peer_port ? PUB_SERVING : PUB_FAILED;
        if (ap_link) {
            uint8_t command[32 + sizeof ap_attempt];
            ap_pending = 0;
            publication = PUB_WAITING;
            ap_attempt++;
            memcpy(command, root, 32);
            memcpy(command + 32, &ap_attempt, sizeof ap_attempt);
            if (!send_ap(AP_PUBLISH, command, sizeof command))
                publication = PUB_FAILED;
        }
        return 0;
    }
    if (q->kind == SOURCE_DROP) {
        uint64_t fetching = peer.fetching;
        if (!share_drop(&peer, root))
            return 2;
        if (store_settle(&before) != 0) {
            peer.fetching = fetching;
            return 2;
        }
        forget_pin(root);
        refresh_holds = 1;
        if (!memcmp(root, publish_root, 32))
            publication = PUB_NONE;
        if (!memcmp(root, peer.root, 32)) {
            ap_pending = 0;
            fetch_failed = 0;
        }
        if (ap_link && peer_port)
            (void)send_ap(AP_DROP, root, 32);
        return 0;
    }
    if (q->kind == SOURCE_ADD || q->kind == SOURCE_ON_DEMAND) {
        int on_demand = q->kind == SOURCE_ON_DEMAND;
        if (q->flags & SOURCE_ONE_VERSION) {
            struct share_roots dropped;
            if (!share_drop_versions(g, root, &dropped) || store_settle(&before) != 0)
                return 2;
            kv_stat(g->s, &before);
            for (uint32_t i = 0; i < dropped.count; i++)
                if (dropped.flags[i] == SHARE_ON_DEMAND)
                    forget_pin(dropped.id[i]);
            refresh_holds |= dropped.count != 0;
        }
        enum share_result result = share_pin(
            g, root, on_demand ? SHARE_ON_DEMAND : SHARE_INSTALLED, &closure);
        if (result == SHARE_OK) {
            if (store_settle(&before) != 0)
                return 2;
            checked_pin(root, &closure.assets);
        }
        if (result == SHARE_OK && on_demand) {
            if (!memcmp(peer.root, root, 32))
                fetch_failed = 0;
            out_put(g->out, "ready locally\n");
            return 0; /* A local run leaves the active publication serving. */
        }
        publication = PUB_NONE;
        ap_pending = 0;
        peer.fetching = 0;
        peer.on_demand = on_demand;
        peer.objects = peer.bytes = 0;
        elapsed = 0;
        fetch_error_size = 0;
        fetch_failed = 0;
        memcpy(peer.root, root, 32);
        if (result == SHARE_OK) {
            if (ap_link && peer_port)
                (void)send_ap(AP_IDLE, NULL, 0);
            out_put(g->out, "installed locally\n");
            return 0;
        }
        if (result != SHARE_MISSING) {
            fetch_failed = 1;
            out_put(g->err, "source: cannot install the program locally\n");
            return 2;
        }
        if (!peer_port) {
            fetch_failed = 1;
            out_put(g->err, "source: assign peer= to the source cell for a fetch\n");
            return 2;
        }
        started = cell_ticks();
        ap_pending = ap_link;
        int sent;
        if (ap_link) {
            /* Two requests for the same root can overlap admission. READY and
             * FAILED echo this attempt so a late response cannot finish its retry. */
            uint8_t command[32 + sizeof ap_attempt];
            ap_attempt++;
            memcpy(command, root, 32);
            memcpy(command + 32, &ap_attempt, sizeof ap_attempt);
            sent = send_ap(AP_FETCH, command, sizeof command);
        } else {
            sent = share_fetch(&peer, started, root);
        }
        if (!sent) {
            ap_pending = 0;
            fetch_failed = 1;
            out_put(g->err, "source: peer port refused the request\n");
            return 2;
        }
        out_put(g->out, "fetching\n");
        return 0;
    }
    if (!graph_begin(g))
        return graph_end(g, 2);
    int installed = share_pinned(g, root, SHARE_INSTALLED);
    if (q->kind == SOURCE_STATUS) {
        status_watched = 1;
        int         last = !memcmp(root, peer.root, 32);
        const char* state =
            last && (peer.fetching || ap_pending)    ? "fetching"
            : last && fetch_failed                   ? "failed"
            : installed                              ? "installed"
            : share_pinned(g, root, SHARE_ON_DEMAND) ? "on-demand"
            : share_pinned(g, root, SHARE_PUBLISHED)
                ? "published"
                : "absent";
        out_printf(
            g->out,
            "%s %u objects %u bytes %llu us\n",
            state,
            last ? peer.objects : 0,
            last ? peer.bytes : 0,
            (unsigned long long)(last ? elapsed : 0));
        if (last && fetch_failed && !peer.fetching && !ap_pending && fetch_error_size)
            out_bytes(g->err, fetch_error, fetch_error_size);
        if (publication != PUB_NONE && !memcmp(root, publish_root, 32))
            out_put(
                g->out,
                publication == PUB_SERVING ? "serving\n"
                : publication == PUB_WAITING
                    ? "connecting\n"
                    : "offline\n");
        return graph_end(g, 0);
    }
    char name[DEF_STR_MAX];
    if (q->kind == SOURCE_PREVIEW) {
        enum share_result result = share_walk(g, root, &closure, name);
        if (result == SHARE_OK && closure.assets.count)
            result = verify_local_assets(&closure.assets, 0);
        if (result == SHARE_OK)
            out_put(g->out, name);
        return graph_end(g, result == SHARE_ERROR ? 2 : 0);
    }
    if (!installed && !share_pinned(g, root, SHARE_ON_DEMAND))
        goto unavailable;
    if (q->kind == SOURCE_HASH) {
        const struct live_pin* pin = checked_pin(root, NULL);
        if (!pin)
            goto unavailable;
        if (!pin->argument[0] || strcmp(pin->argument, q->name))
            return graph_end(g, 2);
        char code[65], argument[65];
        graph_hex(pin->key.code, code);
        graph_hex(pin->declaration, argument);
        out_printf(g->out, "%s %s\n", code, argument);
        return graph_end(g, 0);
    }
    if (share_walk(g, root, &closure, name) != SHARE_OK)
        goto unavailable;
    out_put(g->out, name);
    for (uint32_t i = 0; i < g->u.file_count; i++) {
        struct file* f = &g->u.files[i];
        export_file(NULL, g->u.paths + f->path, g->u.src + f->src_off, f->src_len);
    }
    return graph_end(g, 0);
unavailable:
    out_put(g->err, "source: no verified program pinned at this hash\n");
    return graph_end(g, 2);
}

/* The gateway serves each record separately. Keep at most one incomplete
 * mirror in a private Memory object. Its digest and offset prevent an
 * interleaved or retried request from consuming another stream's data. */
static struct {
    int64_t  mem;
    uint8_t* data;
    uint32_t used, total;
    uint8_t  digest[SHA256_SIZE];
} incoming;

static void drop_import(void) {
    if (incoming.mem > 0 && cell_cap_drop(incoming.mem) != 0)
        fail("drop the import buffer");
    memset(&incoming, 0, sizeof incoming);
}

/* An import's text in parts (SOURCE_CHUNK), of at most max bytes, gathered
 * in incoming: 0 with the whole text there, SOURCE_CONTINUE
 * for the next part, or an error. The caller drops the text once it is used. */
static int64_t chunk_text(const struct source_request* q, uint32_t max) {
    struct source_import_chunk part;
    if (q->text <= sizeof part)
        return SYS_E_INVALID;
    memcpy(&part, transfer, sizeof part);
    uint32_t n = q->text - sizeof part;
    if (part.total <= SOURCE_TEXT_MAX || part.total > max || part.offset > part.total
        || n > part.total - part.offset)
        return SYS_E_INVALID;
    if (part.offset == 0) {
        drop_import();
        uint64_t size = (part.total + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1);
        int64_t  mem = cell_mem_create(size);
        incoming.mem = mem < 0 ? 0 : mem;
        incoming.data = mem < 0 ? NULL : cell_mem_map(mem, NULL);
        if (!incoming.data) {
            drop_import();
            out_printf(&sink_err, "source: no room for a transfer of %u bytes\n", part.total);
            return mem < 0 ? mem : SYS_E_FULL;
        }
        incoming.total = part.total;
        memcpy(incoming.digest, part.digest, sizeof part.digest);
    }
    if (part.offset != incoming.used || part.total != incoming.total
        || memcmp(incoming.digest, part.digest, sizeof part.digest) != 0)
    {
        out_put(&sink_err, "source: transfer changed; retry the request\n");
        return SYS_E_BUSY;
    }
    memcpy(incoming.data + incoming.used, transfer + sizeof part, n);
    incoming.used += n;
    if (incoming.used < incoming.total)
        return SOURCE_CONTINUE;
    uint8_t digest[SHA256_SIZE];
    sha256(incoming.data, incoming.used, digest);
    if (memcmp(digest, incoming.digest, sizeof digest) != 0) {
        drop_import();
        return SYS_E_INVALID;
    }
    return 0;
}

static int64_t import_files(const struct source_request* q) {
    const uint8_t* base = (q->flags & SOURCE_BASE) ? q->base : NULL;
    struct files   f = { (const uint8_t*)transfer, q->text };
    if (!(q->flags & SOURCE_CHUNK))
        return graph_import(&graph, q->session, base, files_load, &f);
    int64_t result = chunk_text(q, SOURCE_IMPORT_MAX);
    if (result)
        return result;
    f = (struct files){ incoming.data, incoming.used };
    result = graph_import(&graph, q->session, base, files_load, &f);
    drop_import();
    return result;
}

#include "apps/source_directory.h"
#include "apps/source_review.h"

/* A source pin has no project history. Reconstitute only the definitions
 * verified by the closure walk. Reading creates no graph roots. A copy
 * becomes visible with the new local session, never by moving a ref. */
static int from_pin(struct graph* g, const struct source_request* q) {
    char entry[DEF_STR_MAX];
    if (!graph_begin(g)
        || (!share_pinned(g, q->base, SHARE_INSTALLED)
            && !share_pinned(g, q->base, SHARE_ON_DEMAND))
        || share_snapshot(g, q->base, &closure, entry) != SHARE_OK)
    {
        out_put(g->err, "The saved program is unavailable on this computer.\n");
        return graph_end(g, 2);
    }
    if (q->kind == SOURCE_SHOW) {
        if (!q->name[0] && !entry[0]) {
            out_put(g->err, "source: choose a definition in the namespace\n");
            return graph_end(g, 2);
        }
        if (!q->name[0])
            out_printf(g->out, "%s\n", entry);
        return graph_end(g, graph_definition_loaded(g, q->name[0] ? q->name : entry));
    }
    if (q->kind == SOURCE_LIST)
        return graph_end(g, graph_list_loaded(g, q->name));

    struct session s = { 0 };
    if (!graph_session_free(g, q->where, q->session))
        return graph_end(g, 2);
    if (graph_ref_get(g, g->r0, q->where, s.base) != 0) {
        out_put(g->err, "Choose a new branch name.\n");
        return graph_end(g, 2);
    }
    /* share_snapshot checked the source using compiler scratch space shared
     * with source resolution. Rebuild the bindings before storing the tree. */
    if (graph_read_loaded(g, 1) != 0)
        return graph_end(g, 2);
    memcpy(s.name, q->session, strlen(q->session) + 1);
    memcpy(s.ref, q->where, strlen(q->where) + 1);
    return graph_end(g, graph_session_store(g, &s, 1));
}

static int64_t run(const struct source_request* q) {
    struct graph* g = &graph;
    if ((q->flags & SOURCE_BASE) && q->kind != SOURCE_IMPORT)
        return from_pin(g, q);
    const char* after = (q->flags & SOURCE_AFTER) != 0 ? q->other : NULL;
    if (q->text != 0 && transfer == NULL) {
        out_put(&sink_err, "source: a text, and no transfer object from the gateway\n");
        return SYS_E_INVALID;
    }
    /* The source cell serves one request at a time. No session edit can
     * interleave between this comparison and the operation below. */
    if ((q->flags & SOURCE_IF_SESSION) || (q->kind == SOURCE_SESSIONS && q->session[0])) {
        struct session s;
        int            named = graph_session_snapshot(g, q->session, &s);
        if (named < 0)
            return 2;
        if (!named) {
            out_printf(g->err, "No source session is named %s.\n", q->session);
            return SOURCE_CHANGED;
        }
        if (q->kind == SOURCE_SESSIONS) {
            char base[65], root[65], other[65];
            graph_hex(s.base, base);
            graph_hex(s.root, root);
            graph_hex(s.other, other);
            out_printf(g->out, "%s %s %s %s\n", s.ref, base, root, other);
            return 0;
        }
        uint8_t revision[64], digest[32];
        memcpy(revision, s.base, 32);
        memcpy(revision + 32, s.root, 32);
        sha256(revision, sizeof revision, digest);
        if (strcmp(s.ref, q->where) || memcmp(digest, q->base, sizeof digest)
            || !zero(s.other, sizeof s.other))
        {
            out_put(
                g->err,
                "The source session no longer matches the expected ref, base and draft tree.\n");
            return SOURCE_CHANGED;
        }
        if (q->kind == SOURCE_BUILD)
            return source_build(g, q, s.root, NULL);
        if (q->kind == SOURCE_DIFF) {
            /* A concurrent commit can move the ref without changing the draft. */
            char base[65];
            graph_hex(s.base, base);
            return graph_diff(g, zero(s.base, 32) ? NULL : base, q->session);
        }
    }
    if (q->kind != SOURCE_COMMIT && (q->flags & SOURCE_IF_ROOT)) {
        struct where w;
        int          ok = graph_begin(g) && graph_where_get(g, q->where, &w);
        graph_end(g, 0);
        if (!ok || memcmp(w.root, q->base, 32)) {
            out_put(g->err, "source: the selected source tree changed\n");
            return SOURCE_CHANGED;
        }
    }
    const char* read_at = q->flags & SOURCE_IF_SESSION ? q->session : q->where;
    switch (q->kind) {
        case SOURCE_OPEN:
            return q->flags & SOURCE_RESUME
                     ? graph_resume(g, q->where, q->session)
                     : graph_open(g, q->where, q->session);
        case SOURCE_SESSIONS: return graph_sessions(g);
        case SOURCE_ABORT:    return graph_abort(g, q->session);
        case SOURCE_PUT:
            if (q->flags & SOURCE_DEFINITION)
                return graph_edit_definition(g, q->session, q->name, transfer, q->text);
            return graph_put(g, q->session, q->name, transfer, q->text, after);
        case SOURCE_REPLACE_ALL:
            return graph_replace_all(g, q->session, q->name, transfer, q->text);
        case SOURCE_DELETE: return graph_delete(g, q->session, q->name);
        case SOURCE_MOVE:   return graph_move(g, q->session, q->name, q->other);
        case SOURCE_PLACE:  return graph_place(g, q->session, q->name, after);
        case SOURCE_IMPORT: return import_files(q);
        case SOURCE_DERIVE: return derive_files(q);
        case SOURCE_REVIEW: return review_files(q);
        case SOURCE_COMMIT: {
            static char message[GRAPH_MESSAGE_MAX + 1];
            if (q->text > GRAPH_MESSAGE_MAX || memchr(transfer, 0, q->text) != NULL) {
                out_printf(
                    &sink_err,
                    "lang: a message is at most %u bytes, with no NUL\n",
                    GRAPH_MESSAGE_MAX);
                return 2;
            }
            memcpy(message, transfer, q->text);
            message[q->text] = 0;
            return graph_commit_if_root(
                g, q->session, message, q->other, (q->flags & SOURCE_IF_ROOT) ? q->base : NULL);
        }
        case SOURCE_MERGE:
            return graph_merge(
                g, q->where, q->other, (q->flags & SOURCE_SESSION) != 0 ? q->session : NULL);
        case SOURCE_CONFLICTS: return graph_conflicts(g, q->session);
        case SOURCE_SHOW:
            if (q->flags & SOURCE_DEFINITION)
                return graph_definition(g, read_at, q->name);
            return (q->flags & SOURCE_NAMESPACE)
                     ? graph_namespace(
                           g, read_at, q->name, (q->flags & SOURCE_TREE) ? q->base : NULL)
                     : graph_show(g, read_at, q->name, q->columns);
        case SOURCE_LIST:  return graph_list(g, read_at, q->name[0] != 0 ? q->name : NULL);
        case SOURCE_FIND:  return graph_find(g, q->where, q->name, q->flags & SOURCE_REFS);
        case SOURCE_BUILD: return source_build(g, q, NULL, NULL);
        case SOURCE_CHECK: return graph_check(g, read_at);
        case SOURCE_HASH:
            if (q->flags == SOURCE_BUILD_PINNED)
                return shared_source(q);
            return graph_hash(g, read_at, q->name);
        case SOURCE_LOG:    return graph_log(g, q->where, (q->flags & SOURCE_HEAD) != 0);
        case SOURCE_DIFF:   return graph_diff(g, q->where, q->other);
        case SOURCE_EXPORT: {
            uint8_t                base[32];
            enum graph_export_kind kind =
                q->flags & SOURCE_EXPORT_TEXT ? GRAPH_EXPORT_SOURCE : GRAPH_EXPORT_MIRROR;
            int status = graph_export(g, q->where, kind, export_file, NULL, base);
            if (status == 0) {
                record_open(AGENT_SOURCE_BASE, sizeof base);
                record_grow(base, sizeof base);
                open_type = 0;
            }
            return status;
        }
        case SOURCE_ADD:
        case SOURCE_ON_DEMAND:
        case SOURCE_PREVIEW:   {
            install_deadline = build_now() + BUILD_RECEIPT_SECONDS * UINT64_C(1000000000);
            int status = shared_source(q);
            install_deadline = 0;
            return status;
        }
        case SOURCE_PUBLISH:
        case SOURCE_STATUS:
        case SOURCE_DROP:
        case SOURCE_PIN_TREE:  return shared_source(q);
        case SOURCE_INSTALLED: return share_list_installed(g);
        case SOURCE_COLLECT:   {
            uint32_t removed;
            if (!share_collect(g, &closure, &removed))
                return 2;
            out_printf(g->out, "%u cached objects collected\n", removed);
            return 0;
        }
        case SOURCE_EXPORT_RANGE: return export_range(q->where);
        case SOURCE_BLOB_PUT:     return blob_put((const uint8_t*)transfer, q->text);
        case SOURCE_BLOB_READ:    return blob_read(q->where, (const uint8_t*)transfer, q->text);
    }
    return SYS_E_INVALID;
}

static void serve(const struct source_request* q) {
    serving = 1;
    graph.now_ms = kvt_now_ms(cell_time());
    struct kv_stat before;
    kv_stat(graph.s, &before);
    int64_t status = request_fields(q) ? run(q) : SYS_E_INVALID;
    job_release();
    int settled = store_settle(&before);
    if (status >= 0 && settled != 0 && status != 2) {
        status = settled;
    }
    serving = 0;
    answer_send(SOURCE_DONE, status);
    if (q->kind == SOURCE_PUBLISH || q->kind == SOURCE_ADD || q->kind == SOURCE_ON_DEMAND
        || q->kind == SOURCE_DROP
        || (q->kind == SOURCE_DERIVE && !(q->flags & SOURCE_LINK) && !status))
        status_changed();
}

/* ---- the refs meeting --------------------------------------------------- */

static void meet(void) {
    notice = 0;
    graph.now_ms = kvt_now_ms(cell_time());
    struct kv_stat before;
    kv_stat(graph.s, &before);
    (void)graph_meet(&graph); /* what it says, said to the log */
    (void)store_settle(&before);
}

/* ---- the loop ----------------------------------------------------------- */

/* A message from the gateway: a request, its capability the transfer
 * object's READ clone the first time. Copied out before the event is done. */
static void from_gateway(const struct sys_event* e, struct source_request* q) {
    if (e->size != sizeof *q || e->ncaps > 1) {
        fail("a message from the gateway that is not cell/source.h's");
    }
    memcpy(q, e->payload, sizeof *q);
    if (e->ncaps == 1) {
        struct sys_mem_info info;
        const char*         p = transfer == NULL ? cell_mem_map((int64_t)e->caps[0], &info) : NULL;
        if (p == NULL || info.size < INIT_TRANSFER_SIZE) {
            fail("the gateway's transfer object, which does not map whole or came twice");
        }
        transfer = p;
    }
}

/* The gateway's TAKEN after a PART, every other event meanwhile kept or
 * refused: a notice for after the request. */
static void wait_taken(void) {
    for (;;) { /* Bound: the gateway answers every PART */
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)cell_sync_endpoint()) {
            notice = 1;
            cell_event_done();
            continue;
        }
        if (asset_event(e) || compiler_event(e) || peer_event(e)) {
            cell_event_done();
            continue;
        }
        if (ap_link && closed_ap_port && e->kind == SYS_EVENT_MESSAGE
            && e->endpoint == closed_ap_port)
        {
            cell_event_done();
            continue;
        }
        if (peer_port && e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)peer_port) {
            defer_peer(e);
            cell_event_done();
            continue;
        }
        if (e->kind == SYS_EVENT_COMMITTED || e->kind == SYS_EVENT_REVISION) {
            cell_event_done();
            continue;
        }
        if (e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)gateway) {
            fail("an event that is no TAKEN while the gateway reads a PART");
        }
        struct source_request q;
        cell_msg_recv(gateway, 1);
        from_gateway(e, &q);
        cell_event_done();
        if (q.kind != SOURCE_TAKEN) {
            fail("a request while the gateway reads a PART");
        }
        return;
    }
}

/* The desktop waits for the graph to be usable before attaching its gateway. */
const uint32_t cell_starts_itself = 1;

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry) {
        /* An unnamed fork inherits the binary's Spaces. Revoke both
         * (including the runtime heap mapping) before reading any input.
         * A child uses data stacks and private Memory for scratch. */
        if (cell_cap_drop((int64_t)boot->store) || cell_cap_drop((int64_t)boot->heap))
            fail("cannot release a child's Spaces");
    }
    if (boot->entry == REVIEW_ENTRY) {
        review_main();
        return;
    }
    gateway = (int64_t)boot->boot_cap;
    if (gateway == 0) {
        fail("no boot endpoint: run with source=<this cell> and gateway=");
    }
    cell_msg_recv(gateway, 1);
    answers_mem = cell_mem_create(SOURCE_REPLY_SIZE);
    answers = answers_mem < 0 ? NULL : cell_mem_map(answers_mem, NULL);
    if (answers == NULL) {
        fail("the reply object");
    }
    peer.g = &graph;
    peer.send = send_peer;
    peer.reserve = reserve_buffer;
    store_open();
    struct kv_stat at_open;
    kv_stat(graph.s, &at_open);
    if (share_restore_runs(&graph, &closure) || store_settle(&at_open))
        fail("restoring retained source runs");
    graph.hold_assets = hold_assets;
    graph.transfer_assets = transfer_assets;
    graph.verify_local_assets = verify_local_assets;
    cell_ready();
    SAY("source: the source graph, for the gateway\n");
    for (;;) { /* Bound: the run's end ends the cell */
        if (!peer.offering)
            release_buffer(SHARE_OUTGOING);
        if (!peer.fetching) {
            release_buffer(SHARE_INCOMING);
            release_buffer(SHARE_RECORD);
        }
        if (notice) {
            meet();
        }
        if (deferred_size >= 0) {
            if (!ap_link)
                share_feed(&stream, deferred, (uint32_t)deferred_size, receive_peer, NULL);
            else if (peer_port)
                ap_feed(deferred, (uint32_t)deferred_size);
            deferred_size = -1;
        }
        if (refresh_holds && asset_updates && build_now() >= refresh_at) {
            if (asset_session)
                refresh_holds = !refresh_asset_holds();
            else
                (void)request_asset_session(build_now());
            refresh_at = refresh_holds ? build_now() + FS_WAIT_NS : 0;
        }
        const struct sys_event* e = cell_event_next();
        if (e == NULL) {
            if (peer_port && !credit) {
                credit = 1;
                cell_msg_recv(peer_port, 1);
            }
            if (refresh_holds && asset_updates) {
                (void)cell_wait_until(refresh_at);
                continue;
            }
            e = cell_event_wait();
        }
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)gateway)
            cell_msg_recv(gateway, 1);
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)gateway
            && e->size == sizeof(struct sys_boot_message) && e->ncaps == 3 && !build_jobs)
        {
            struct sys_boot_message m;
            memcpy(&m, e->payload, sizeof m);
            if (m.kind != SYS_BOOT_BUILD)
                fail("unexpected compiler grant");
            compiler = (int64_t)e->caps[0];
            build_jobs = (int64_t)e->caps[1];
            cell_msg_recv(build_jobs, 1);
            cell_msg_recv(compiler, SYS_CQ_ENTRIES);
            struct sys_mem_info info;
            job_bytes = cell_mem_map((int64_t)e->caps[2], &info);
            if (!job_bytes || info.size < INIT_TRANSFER_SIZE)
                fail("build result memory");
            memcpy(frontend, m.path, 32);
            memcpy(backend, m.path + 32, 32);
            cell_event_done();
            continue;
        }
        if (build_jobs && e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)build_jobs) {
            cell_msg_recv(build_jobs, 1);
            if ((e->size == sizeof(struct build_choice) || e->size == 32) && e->ncaps == 1) {
                struct build_choice choice = { 0 };
                bool                boot = e->size == 32;
                memcpy(&choice, e->payload, e->size);
                int64_t reply = (int64_t)e->caps[0];
                cell_event_done();
                struct build_root      root;
                struct sys_program_key key;
                private_build = 1;
                diagnostic_size = 0;
                int64_t status =
                    boot ? local_root(choice.source, &root) : selected_entry(&choice, &key);
                private_build = 0;
                const void* answer = boot ? (const void*)&root : (const void*)&key;
                int64_t     sent =
                    status
                        ? cell_msg_send(reply, &status, sizeof status, NULL, 0, 0)
                        : cell_msg_send(reply, answer, boot ? sizeof root : sizeof key, NULL, 0, 0);
                if ((sent < 0 && sent != SYS_E_CLOSED) || cell_cap_drop(reply) < 0)
                    fail("local source root reply");
                continue;
            }
            struct build_request q;
            if (e->size != sizeof q || e->ncaps != 1)
                fail("invalid private build request");
            memset(&job, 0, sizeof job);
            memcpy(&q, e->payload, sizeof q);
            job.identity = q.identity;
            memcpy(job_source, q.source, 32);
            uint64_t reserve = (BUILD_SECONDS + 1) * UINT64_C(1000000000);
            lookup_deadline = q.deadline > reserve ? q.deadline - reserve : 0;
            int64_t reply = (int64_t)e->caps[0];
            cell_event_done();
            private_build = 1;
            build_failure.status = INIT_E_BUILD;
            diagnostic_size = 0;
            struct kv_stat before;
            kv_stat(graph.s, &before);
            job.meta.version = 2;
            int status = 2;
            if (lookup_expired())
                out_put(&sink_err, "source: checked build request expired in the queue\n");
            else {
                const char* failure = wait_compiler(WAIT_INFO, build_now() + UINT64_C(1000000000));
                if (failure)
                    out_printf(&sink_err, "source: %s\n", failure);
                else
                    status = source_build(&graph, NULL, NULL, NULL);
            }
            /* A failed private build can also have tried to pin a root. */
            if (store_settle(&before) != 0)
                status = 2;
            private_build = 0;
            if (!compiler)
                build_failure.status = INIT_E_COMPILER;
            int64_t sent =
                status ? cell_msg_send(
                             reply, &build_failure, sizeof(int64_t) + diagnostic_size, NULL, 0, 0)
                       : job_answer(reply, q.deadline);
            job_release();
            if ((sent < 0 && sent != SYS_E_CLOSED && sent != SYS_E_FULL)
                || cell_cap_drop(reply) < 0)
                fail("private build completion");
            continue;
        }
        if (asset_event(e) || compiler_event(e) || peer_event(e)) {
            cell_event_done();
            continue;
        }
        if (ap_link && closed_ap_port && e->kind == SYS_EVENT_MESSAGE
            && e->endpoint == closed_ap_port)
        {
            cell_event_done();
            continue;
        }
        if (peer_port && e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)peer_port) {
            defer_peer(e);
            cell_event_done();
            continue;
        }
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)gateway
            && e->size == sizeof(struct sys_boot_message) && e->ncaps == 2)
        {
            struct sys_boot_message m;
            memcpy(&m, e->payload, sizeof m);
            if (m.kind != SYS_BOOT_SOURCE_ASSETS || m.code != 0 || asset_updates)
                fail("unexpected source asset grant");
            refresh_holds = 1;
            asset_session = (int64_t)e->caps[0];
            cell_msg_recv(asset_session, 1);
            asset_updates = (int64_t)e->caps[1];
            cell_msg_recv(asset_updates, 1);
            cell_event_done();
            continue;
        }
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)gateway
            && e->size == sizeof(struct sys_boot_message) && e->ncaps == 1)
        {
            struct sys_boot_message m;
            memcpy(&m, e->payload, sizeof m);
            if (m.kind == SYS_BOOT_SYSTEM_ASSETS && !catalog.entries) {
                if (m.code <= 0
                    || !system_assets_open(&catalog, (int64_t)e->caps[0], (uint64_t)m.code))
                    fail("invalid public blob catalog");
                cell_event_done();
                continue;
            }
        }
        if (!peer_port && e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)gateway
            && e->size == sizeof(struct sys_boot_message) && e->ncaps == 1)
        {
            struct sys_boot_message m;
            memcpy(&m, e->payload, sizeof m);
            if (m.kind != SYS_BOOT_PEER || m.flags > SOURCE_PEER_AP)
                fail("unexpected source boot grant");
            ap_link = m.flags == SOURCE_PEER_AP;
            peer_port = (int64_t)e->caps[0];
            cell_event_done();
            SAY("source: peer port for source sharing\n");
            continue;
        }
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)cell_sync_endpoint()) {
            notice = 1;
            cell_event_done();
            continue;
        }
        if (e->kind == SYS_EVENT_COMMITTED || e->kind == SYS_EVENT_REVISION) {
            cell_event_done();
            continue;
        }
        /* The last gateway pull can complete before init halts the instance.
         * A nonzero sequence would instead mean a discarded reply. */
        if (e->kind == SYS_EVENT_CLOSED && e->endpoint == (uint64_t)gateway
            && e->size == sizeof(uint64_t) && !e->ncaps)
        {
            uint64_t seq;
            memcpy(&seq, e->payload, sizeof seq);
            if (!seq) {
                cell_event_done();
                continue;
            }
        }
        if (e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)gateway) {
            fail("an event the source cell does not expect");
        }
        struct source_request q;
        from_gateway(e, &q);
        cell_event_done();
        if (q.kind == SOURCE_TAKEN) {
            fail("a TAKEN with no PART");
        }
        serve(&q);
    }
}
