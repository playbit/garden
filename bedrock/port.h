/* bedrock/port.h: the console ports (docs/m6.md 2, docs/kvts.md 5): ports of
 * the console device that vzrun bridges to Unix sockets on the Mac, one
 * per purpose. The agent port, port 1, carries the agent's records to the
 * gateway; the peer port, port 2, carries another Garden's bytes to the
 * cell peer= names; the GPU port, port 3, which vzrun serves itself,
 * carries the knocks that wake a side of the GPU ring (cell/gpu.h); the
 * vault port, port 9, carries the device secret to the cell vault= names
 * and that cell's answers back (docs/vault.md). Bedrock
 * copies bytes and parses none: what comes in is messages queued at the
 * port's cell-side endpoint for whoever holds RECV on it, what is sent on
 * that endpoint goes out. The port lives as long as a capability with
 * RECV on its endpoint does, in a table or in transit (docs/mailbox.md
 * 13, decision 18). The main thread reads and writes a port; a cell's
 * thread queues bytes to write, under the lock. */
#ifndef BEDROCK_PORT_H
#define BEDROCK_PORT_H

#include <stdbool.h>
#include <stdint.h>

#define PORT_AGENT 0 /* /dev/vport<n>p1: the agent's records (docs/m6.md 2) */
#define PORT_PEER  1 /* /dev/vport<n>p2: the other Garden's bytes (docs/kvts.md 5) */
#define PORT_GPU   2 /* /dev/vport<n>p3: the GPU ring's knocks (docs/m7.md 3) */
#define PORT_VAULT 3 /* /dev/vport<n>p9: the vault's unlock source (docs/vault.md) */
#define PORT_COUNT 4

/* The installation key the runner writes to port 8 each time it is opened:
 * false when no such port connects or the 32 bytes do not come in time. */
bool port_read_key(uint8_t key[32]);

#define PORT_NODE_SIZE 15 /* "/dev/vport0p11" and its NUL */

/* Opens port k, 0 to 9 or the boot report port 11, of vzrun's console device: /dev/vport<n>p<k>,
 * where n is the device's index among every virtio device of the guest,
 * so the first ten are tried. access is LINUX_O_RDONLY or LINUX_O_RDWR;
 * the descriptor is nonblocking. The descriptor, with the node's path in
 * path, or -1 when no device has the port. Ends Bedrock when a node is there
 * and cannot be opened. For bedrock/input.c (port 0), bedrock/time.c (port 4)
 * and bedrock/gpu.c (port 5, the ring port) too, whose ports Bedrock reads itself. */
int64_t port_node_open(uint32_t k, int64_t access, char path[PORT_NODE_SIZE]);
/* The same port once the host has connected its end: within a second, or -1. */
int64_t port_host_open(uint32_t node);
/* Send Bedrock diagnostics to the host on a foreground system boot.
 * Cell stdout stays on the ordinary console across execution of a slot. */
void port_boot_report(void);
/* One-shot KMS debug image only. Give the gateway a local agent peer. */
extern int port_debug;
extern int port_review;
/* Stop local service groups before a panel restart, including a failed trial. */
bool     port_start_service(uint32_t which, void (*exec)(void*), void* arg);
void     port_stop_services(void);
bool     port_review_key(uint16_t key, uint64_t stamp);
uint64_t port_review_closed(void);
/* Opens port which and joins the main thread's wait with it. 1 when there
 * is one, 0 when not. */
int port_open(uint32_t which);
/* A browser with no peer can use the same bounded port slot for anonymous
 * reads. Its device number is distinct from the native peer port. */
int port_open_blob_read(void);
/* The Channel of an open port: the cell side, where the port's bytes
 * queue as messages, held with RECV by a cell or in transit to one, and
 * the port's end, whose messages go out. Reading starts here. */
void port_bind(uint32_t which, uint32_t endpoint, uint32_t port_endpoint);
/* The last capability with RECV on endpoint is gone: a port bound to it
 * reads no further and its endpoints are forgotten; what waits to go out
 * still goes, and a send toward the port's end is SYS_E_CLOSED from now
 * on, since Bedrock holds no RECV there (bedrock_holds in bedrock/main.c). Nothing for
 * an endpoint that is no port's. */
void port_closed(uint32_t endpoint);
/* A descriptor of the main thread's wait is ready with events: the port's
 * bytes become messages at its endpoint, and what waits to go out goes
 * as far as the port takes it. 1 when fd was a port's, else 0. */
int port_readable(int64_t fd, uint32_t events);
/* The port whose end is this endpoint: its index, or PORT_COUNT for none. */
uint32_t port_of_endpoint(uint32_t endpoint);
/* n bytes sent on the port's end, which port_of_endpoint named: written
 * now, or kept until the port is writable. 0, or SYS_E_FULL when the
 * port's ring would not hold them. Under the lock. */
int64_t port_send(uint32_t which, const uint8_t* bytes, uint64_t n);
/* Messages were taken: a port whose full queue paused its reading resumes
 * when the queue has room again. Return the endpoint of a newly queued
 * build or browser blob EOF to offer, or UINT32_MAX. */
uint32_t port_resume(void);
/* Whether a port is open and bound, its endpoint held somewhere: the
 * deadlock rule keeps the run while one is. */
int port_pending(void);
/* At the end of a run: each open port's bytes each way, and its pauses. */
void port_report(void);

#endif /* BEDROCK_PORT_H */
