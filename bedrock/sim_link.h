/* bedrock/sim_link.h: the link between two cells of a simulated run
 * (docs/sim.md, "The link"), behind the seam of the UDP Channel
 * (bedrock/udp.c). By the thread with the turn. */
#ifndef BEDROCK_SIM_LINK_H
#define BEDROCK_SIM_LINK_H

#include <stdbool.h>
#include <stdint.h>

/* A direction's settings: nanoseconds, bytes a second, bytes that wait for
 * the wire, and packets of a thousand. */
enum sim_link_setting {
    SIM_LINK_LATENCY,
    SIM_LINK_JITTER,
    SIM_LINK_RATE,
    SIM_LINK_QUEUE,
    SIM_LINK_LOSS,
    SIM_LINK_REORDER,
    SIM_LINK_SETTINGS
};
/* What became of its packets, and the bytes that wait for the wire now. */
enum sim_link_count {
    SIM_LINK_SENT,
    SIM_LINK_HEARD,
    SIM_LINK_OVERTAKEN, /* of those, the ones heard after one sent later */
    SIM_LINK_FULL,
    SIM_LINK_LOST,
    SIM_LINK_UNHEARD, /* the receiver's Channel was full or gone */
    SIM_LINK_WAITING,
    SIM_LINK_COUNTS
};

/* Cell i's end of the link, i 0 or 1, and Bedrock's end of that Channel. */
void sim_link_open(uint32_t i, uint32_t here, uint32_t bedrocks);
bool sim_link_is_open(void);
/* Whether object is Bedrock's end of one of the two Channels. */
bool sim_link_end(uint32_t object);
/* A message sent on it: 0, or SYS_E_INVALID as bedrock/udp.c's. */
int64_t sim_link_send(uint32_t object, const uint8_t* bytes, uint64_t size);
/* Nobody can receive on the endpoint any more. */
void sim_link_closed(uint32_t endpoint);
/* false: a value the setting does not take, or no link. */
bool     sim_link_set(uint32_t i, enum sim_link_setting which, uint64_t value);
uint64_t sim_link_count(uint32_t i, enum sim_link_count which);
/* SIM_ARRIVAL came: the packet that is due. */
void sim_link_arrive(void);

#endif /* BEDROCK_SIM_LINK_H */
