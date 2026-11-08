/* sv/agent.h: the agent port (docs/m6.md 2): a port of the console device
 * that vzrun bridges to a Unix socket on the Mac, carrying the agent's
 * records both ways. sv copies bytes and parses none: what comes in is
 * messages on the gateway cell's endpoint, what the gateway sends on that
 * endpoint goes out. Nothing else in sv names the port. The main thread
 * reads and writes the port; a cell's thread queues bytes to write, under
 * the lock. */
#ifndef SV_AGENT_H
#define SV_AGENT_H

#include <stdint.h>

#define AGENT_OUT_MAX                                                          \
    0x400000 /* bytes kept for the port while it is not writable: a whole tree \
              */

/* Opens the port, /dev/vport<n>p1, and joins the main thread's wait with
 * it. 1 when there is one, 0 when not. */
int agent_open(void);
/* A descriptor of the main thread's wait is ready with events: the port's
 * bytes become messages on the gateway's endpoint, and what waits to go
 * out goes as far as the port takes it. 1 when fd was the port's, else 0. */
int agent_readable(int64_t fd, uint32_t events);
/* n bytes the gateway sent: written now, or kept until the port is
 * writable. 0, or SYS_E_FULL when AGENT_OUT_MAX would not hold them. Under
 * the lock. */
int64_t agent_send(const uint8_t* bytes, uint64_t n);
/* The gateway took messages: reading resumes if a full queue paused it. */
void agent_resume(void);
/* Whether a port is open: the deadlock rule keeps the run while it is. */
int agent_pending(void);
/* At the end of a run: the bytes each way, and the pauses. */
void agent_report(void);

#endif /* SV_AGENT_H */
