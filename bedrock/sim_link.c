/* bedrock/sim_link.c: simlink=1 of a simulated run (docs/sim.md, "The link").
 * Cells 0 and 1 of a line without init each boot with a UDP Channel. What
 * one sends the other hears, at 10.0.0.1 and 10.0.0.2, after the link's
 * queue, rate, latency, loss and disorder. No socket is behind it. A
 * packet's fate and time are settled when it is sent, from the clock, the
 * settings and the seed. */
#include "bedrock/sim_link.h"

#include "cell/sys.h"
#include "bedrock/bedrock.h"
#include "bedrock/cap.h"
#include "bedrock/cell.h"
#include "bedrock/host.h"
#include "bedrock/mem.h"
#include "bedrock/sim.h"

/* Packets under way in one direction. One more is refused as by a full
 * queue. 64 KiB of full packets are 45. */
#define FLIGHTS  512
#define SECOND   UINT64_C(1000000000)
#define THOUSAND 1000
#define PORT     1000 /* both ends' */

struct flight {
    uint64_t due;    /* 0: free */
    uint64_t starts; /* when its first byte is on the wire, and it waits no more */
    uint64_t number;
    uint32_t size;
    bool     lost;
    uint8_t  bytes[SYS_UDP_MAX];
};

/* One direction, from cell i. */
struct way {
    uint32_t       here;     /* the endpoint cell i receives on, UINT32_MAX when closed */
    uint32_t       bedrocks; /* its other end */
    uint64_t       set[SIM_LINK_SETTINGS];
    uint64_t       count[SIM_LINK_COUNTS];
    uint64_t       free_at; /* when the last byte sent is on the wire */
    uint64_t       newest;  /* the highest number heard */
    struct flight* flights;
};
static struct way way[2] = {
    { .here = UINT32_MAX, .bedrocks = UINT32_MAX }, { .here = UINT32_MAX, .bedrocks = UINT32_MAX }
};

/* 100 Mbit/s, 10 ms and 64 KiB before the bottleneck. */
static const uint64_t defaults[SIM_LINK_SETTINGS] = {
    [SIM_LINK_LATENCY] = 10000000, [SIM_LINK_RATE] = 12500000, [SIM_LINK_QUEUE] = 65536
};

void sim_link_open(uint32_t i, uint32_t here, uint32_t bedrocks) {
    if (i > 1 || way[i].flights != NULL)
        bedrock_die("bug: a simulated link has two ends, opened once");
    way[i].here = here;
    way[i].bedrocks = bedrocks;
    memcpy(way[i].set, defaults, sizeof defaults);
    way[i].flights = (struct flight*)(void*)host_map_zero(FLIGHTS * sizeof(struct flight));
    if (way[i].flights == NULL)
        bedrock_die("simlink=: no room for the packets under way");
}

bool sim_link_is_open(void) {
    return way[1].flights != NULL;
}

bool sim_link_end(uint32_t object) {
    return object != UINT32_MAX && (object == way[0].bedrocks || object == way[1].bedrocks);
}

void sim_link_closed(uint32_t endpoint) {
    for (uint32_t i = 0; i < 2; i++) {
        if (endpoint != way[i].here)
            continue;
        /* As udp_closed: the only SEND on it is Bedrock's. */
        if (object_release(way[i].bedrocks, SYS_RIGHT_SEND) != ENDPOINT_NO_SENDERS)
            bedrock_die("bug: a simulated link's end has another sender");
        way[i].here = way[i].bedrocks = UINT32_MAX;
    }
}

bool sim_link_set(uint32_t i, enum sim_link_setting which, uint64_t value) {
    if (i > 1 || way[i].flights == NULL || value > 60 * SECOND) /* no sum below leaves 64 bits */
        return false;
    if (which == SIM_LINK_RATE && value == 0)
        return false; /* loss 1000 is how a link is cut */
    if ((which == SIM_LINK_LOSS || which == SIM_LINK_REORDER) && value > THOUSAND)
        return false;
    way[i].set[which] = value;
    return true;
}

uint64_t sim_link_count(uint32_t i, enum sim_link_count which) {
    const struct way* w = &way[i];
    if (which != SIM_LINK_WAITING)
        return w->count[which];
    uint64_t waiting = 0;
    for (uint32_t k = 0; k < FLIGHTS; k++) {
        if (w->flights[k].due != 0 && w->flights[k].starts > sim_now())
            waiting += w->flights[k].size;
    }
    return waiting;
}

/* The earliest arrival, and of two at one time cell 0's, then the one sent
 * first. */
static struct flight* first(uint32_t* i) {
    struct flight* best = NULL;
    for (uint32_t k = 0; k < 2 * FLIGHTS; k++) {
        struct flight* f = &way[k / FLIGHTS].flights[k % FLIGHTS];
        if (f->due == 0 || (best != NULL && f->due > best->due))
            continue;
        if (best != NULL && f->due == best->due && (*i != k / FLIGHTS || f->number > best->number))
            continue;
        best = f;
        *i = k / FLIGHTS;
    }
    return best;
}

static void timer_arm(void) {
    uint32_t             i = 0;
    const struct flight* f = first(&i);
    sim_timer_set(SIM_ARRIVAL, f == NULL ? 0 : f->due);
}

/* When packet f of w starts and arrives. Three draws for each, so that a
 * setting's change moves no other's. */
static void schedule(struct way* w, struct flight* f, uint32_t i) {
    f->starts = w->free_at > sim_now() ? w->free_at : sim_now();
    w->free_at = f->starts + (f->size * SECOND + w->set[SIM_LINK_RATE] - 1) / w->set[SIM_LINK_RATE];
    f->lost = sim_draw(i) % THOUSAND < w->set[SIM_LINK_LOSS];
    bool late = sim_draw(i) % THOUSAND < w->set[SIM_LINK_REORDER];
    f->due = w->free_at + w->set[SIM_LINK_LATENCY] + sim_draw(i) % (w->set[SIM_LINK_JITTER] + 1);
    if (late)
        f->due += w->set[SIM_LINK_LATENCY]; /* behind those sent after it */
}

int64_t sim_link_send(uint32_t object, const uint8_t* bytes, uint64_t size) {
    const uint64_t          header = offsetof(struct sys_udp_datagram, data);
    struct sys_udp_datagram m;
    uint32_t                i = object == way[1].bedrocks;
    struct way*             w = &way[i];
    if (size < header || size > sizeof m)
        return SYS_E_INVALID;
    memcpy(&m, bytes, header);
    if (m.kind != SYS_UDP_DATAGRAM || m.port == 0)
        return SYS_E_INVALID; /* and no route to ask for: the link is there from the start */
    uint32_t       length = (uint32_t)(size - header);
    uint64_t       number = ++w->count[SIM_LINK_SENT];
    const uint8_t  to[4] = { 10, 0, 0, (uint8_t)(2 - i) };
    struct flight* f = NULL;
    for (uint32_t k = 0; k < FLIGHTS && f == NULL; k++)
        f = w->flights[k].due == 0 ? &w->flights[k] : NULL;
    /* One that finds the wire free does not wait, however short the queue. */
    bool room = w->free_at <= sim_now()
             || sim_link_count(i, SIM_LINK_WAITING) + length <= w->set[SIM_LINK_QUEUE];
    if (memcmp(m.address, to, sizeof to) != 0 || m.port != PORT) {
        w->count[SIM_LINK_LOST]++;
        sim_packet("drop no-route", i, number, length);
    } else if (f == NULL || !room) {
        w->count[SIM_LINK_FULL]++;
        sim_packet("drop full", i, number, length);
    } else {
        f->number = number;
        f->size = length;
        memcpy(f->bytes, bytes + header, length);
        schedule(w, f, i);
        sim_packet("send", i, number, length);
        timer_arm();
    }
    return 0; /* a sender is told of no loss, as by a wire */
}

void sim_link_arrive(void) {
    uint32_t       i = 0;
    struct flight* f = first(&i);
    if (f == NULL)
        bedrock_die("bug: no packet is due");
    struct way*             w = &way[i];
    uint32_t                to = way[1 - i].here;
    struct sys_udp_datagram m = {
        .kind = SYS_UDP_DATAGRAM, .port = PORT, .address = { 10, 0, 0, (uint8_t)(1 + i) }
    };
    memcpy(m.data, f->bytes, f->size);
    f->due = 0;
    bedrock_lock();
    if (f->lost) {
        w->count[SIM_LINK_LOST]++;
        sim_packet("drop lost", i, f->number, f->size);
    } else if (to == UINT32_MAX || object_queue(to)->count == SYS_CHANNEL_DEPTH) {
        w->count[SIM_LINK_UNHEARD]++;
        sim_packet("drop unheard", i, f->number, f->size);
    } else {
        w->count[SIM_LINK_HEARD]++;
        w->count[SIM_LINK_OVERTAKEN] += f->number < w->newest;
        w->newest = f->number > w->newest ? f->number : w->newest;
        sim_packet("hear", i, f->number, f->size);
        uint64_t size = offsetof(struct sys_udp_datagram, data) + f->size;
        if (queue_push(object_queue(to), (const uint8_t*)&m, size, NULL, 0, UINT32_MAX, 0, 0)
            == NULL)
            bedrock_die("bug: a simulated packet to a queue with no room");
        cell_offer(to);
    }
    bedrock_unlock();
    timer_arm();
}
