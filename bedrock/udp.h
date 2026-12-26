/* An opt-in Linux UDP socket. Init receives its Channel at boot.
 * Calls changing it run under Bedrock's lock. */
#ifndef BEDROCK_UDP_H
#define BEDROCK_UDP_H
#include <stdint.h>

void udp_open(uint32_t endpoint, uint32_t peer, int dhcp);
void udp_closed(uint32_t endpoint);
/* Whether the watched socket can wake a waiting cell. */
int  udp_pending(void);
int  udp_peer(uint32_t object);
void udp_resume(void);
int  udp_readable(uint64_t key);
/* A message to object, for which udp_peer is true. */
int64_t udp_send(uint32_t object, const uint8_t* bytes, uint64_t size);

#endif
