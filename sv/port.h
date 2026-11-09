/* sv/port.h: the console ports (docs/m6.md 2, docs/kvts.md 5): ports of
 * the console device that vzrun bridges to Unix sockets on the Mac, one
 * per purpose. The agent port, port 1, carries the agent's records to the
 * gateway; the peer port, port 2, carries another Garden's bytes to the
 * cell peer= names. sv copies bytes and parses none: what comes in is
 * messages on the holder's endpoint, what the holder sends on that
 * endpoint goes out. The main thread reads and writes a port; a cell's
 * thread queues bytes to write, under the lock. */
#ifndef SV_PORT_H
#define SV_PORT_H

#include <stdint.h>

struct cell;

#define PORT_AGENT 0 /* /dev/vport<n>p1: the agent's records (docs/m6.md 2) */
#define PORT_PEER  1 /* /dev/vport<n>p2: the other Garden's bytes (docs/kvts.md 5) */
#define PORT_COUNT 2
#define PORT_OUT_MAX                                                         \
    0x400000 /* bytes kept for a port while it is not writable: a whole tree \
              */

/* Opens port which and joins the main thread's wait with it. 1 when there
 * is one, 0 when not. */
int port_open(uint32_t which);
/* The Channel of an open port: the holder's end, where the port's bytes
 * queue as messages, and the port's end, whose messages go out. Reading
 * starts here. */
void port_bind(uint32_t which, struct cell* holder, uint32_t endpoint, uint32_t port_endpoint);
/* c is done: a port it held reads no further and its endpoints are
 * forgotten; what waits to go out still goes. */
void port_unbind(struct cell* c);
/* A descriptor of the main thread's wait is ready with events: the port's
 * bytes become messages on its holder's endpoint, and what waits to go
 * out goes as far as the port takes it. 1 when fd was a port's, else 0. */
int port_readable(int64_t fd, uint32_t events);
/* The port whose end is this endpoint: its index, or PORT_COUNT for none. */
uint32_t port_of_endpoint(uint32_t endpoint);
/* n bytes the holder sent: written now, or kept until the port is
 * writable. 0, or SYS_E_FULL when PORT_OUT_MAX would not hold them. Under
 * the lock. */
int64_t port_send(uint32_t which, const uint8_t* bytes, uint64_t n);
/* c took messages: a port it holds resumes reading if a full queue paused
 * it. */
void port_resume(struct cell* c);
/* Whether a port is open with its holder alive: the deadlock rule keeps
 * the run while one is. */
int port_pending(void);
/* At the end of a run: each open port's bytes each way, and its pauses. */
void port_report(void);

#endif /* SV_PORT_H */
